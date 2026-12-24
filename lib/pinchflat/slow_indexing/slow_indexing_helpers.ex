defmodule Pinchflat.SlowIndexing.SlowIndexingHelpers do
  @moduledoc """
  Methods for performing slow indexing tasks and managing the indexing process.

  Many of these methods are made to be kickoff or be consumed by workers.
  """

  use Pinchflat.Media.MediaQuery

  require Logger

  alias Pinchflat.Repo
  alias Pinchflat.Media
  alias Pinchflat.Tasks
  alias Pinchflat.Sources
  alias Pinchflat.Settings
  alias Pinchflat.Sources.Source
  alias Pinchflat.Media.MediaItem
  alias Pinchflat.Media.AvailabilityPolicy
  alias Pinchflat.YtDlp.MediaCollection
  alias Pinchflat.Utils.FilesystemUtils
  alias Pinchflat.Downloading.DownloadingHelpers
  alias Pinchflat.SlowIndexing.IndexPlan
  alias Pinchflat.SlowIndexing.FileFollowerServer
  alias Pinchflat.Downloading.DownloadOptionBuilder
  alias Pinchflat.SlowIndexing.MediaCollectionIndexingWorker

  alias Pinchflat.YtDlp.Media, as: YtDlpMedia

  # Seconds between requests
  @long_pause 10
  @first_look_videos 3

  @doc """
  Kills old indexing tasks and starts a new task to index the media collection.

  The job is delayed based on the source's `index_frequency_minutes` setting unless
  one of the following is true:
    - The `force` option is set to true
    - The source has never been indexed before
    - The source has been indexed before, but the last indexing job was more than
      `index_frequency_minutes` ago

  Returns {:ok, %Task{}}
  """
  def kickoff_indexing_task(%Source{} = source, job_args \\ %{}, job_opts \\ []) do
    job_offset_seconds = if job_args[:force], do: 0, else: calculate_job_offset_seconds(source)

    Tasks.delete_pending_tasks_for(source, "MediaCollectionIndexingWorker", include_executing: true)

    MediaCollectionIndexingWorker.kickoff_with_task(source, job_args, job_opts ++ [schedule_in: job_offset_seconds])
  end

  @doc """
  A helper method to delete all indexing-related tasks for a source.
  Optionally, you can include executing tasks in the deletion process.

  Returns :ok
  """
  def delete_indexing_tasks(%Source{} = source, opts \\ []) do
    include_executing = Keyword.get(opts, :include_executing, false)

    Tasks.delete_pending_tasks_for(source, "FastIndexingWorker", include_executing: include_executing)
    Tasks.delete_pending_tasks_for(source, "MediaCollectionIndexingWorker", include_executing: include_executing)
  end

  @doc """
  Given a media source, creates (indexes) the media by creating media_items for each
  media ID in the source. Afterward, kicks off a download task for each pending media
  item belonging to the source. Returns a list of media items or changesets
  (if the media item couldn't be created).

  Indexing is slow and usually returns a list of all media data at once for record creation.
  To help with this, we use a file follower to watch the file that yt-dlp writes to
  so we can create media items as they come in. This parallelizes the process and adds
  clarity to the user experience. This has a few things to be aware of which are documented
  below in the file watcher setup method.

  Additionally, in the case of a repeat index we create a download archive file that
  contains some media IDs that we've indexed in the past. Note that this archive doesn't
  contain the most recent IDs but rather a subset of IDs that are offset by some amount.
  Practically, this means that we'll re-index a small handful of media that we've recently
  indexed, but this is a good thing since it'll let us pick up on any recent changes to the
  most recent media items.

  We don't create a download archive for playlists (only channels), nor do we create one if
  the indexing was forced by the user.

  NOTE: downloads are only enqueued if the source is set to download media. Downloads are
  also enqueued for ALL pending media items, not just the ones that were indexed in this
  job run. This should ensure that any stragglers are caught if, for some reason, they
  weren't enqueued or somehow got de-queued.

  Available options:
    - `was_forced`: Whether the indexing was forced by the user

  Returns [%MediaItem{} | %Ecto.Changeset{}]
  """
  def index_and_enqueue_download_for_media_items(%Source{} = source, opts \\ []) do
    # The media_profile is needed to determine the quality options to _then_ determine a more
    # accurate predicted filepath
    source = Repo.preload(source, [:media_profile])
    take_first_look(source)

    # See the method definition below for more info on how file watchers work
    # (important reading if you're not familiar with it)
    {media_attributes, finished?} =
      source
      |> setup_file_watcher_and_kickoff_indexing(opts)
      |> indexing_outcome(source)

    # Reload because the source may have been updated during the (long-running) indexing process
    # and important settings like `download_media` may have changed.
    source = Repo.reload!(source)

    result =
      Enum.map(media_attributes, fn media_attrs ->
        # Apply the same availability policy here as the file-follower path so both code paths
        # produce consistent prevent_download / download_prevented_reason values. The source was
        # already reloaded just above (post-indexing), so we do NOT reload per item here — that
        # would fire one extra SELECT for every media item in a (potentially huge) collection.
        extra_attrs = AvailabilityPolicy.attrs(media_attrs.availability, source)

        case Media.create_media_item_from_backend_attrs(source, media_attrs, extra_attrs) do
          {:ok, media_item} -> media_item
          {:error, changeset} -> changeset
        end
      end)

    # Only a finished index counts. Until then the next run resumes the first index
    # (see build_download_archive_options) instead of stopping at the newest videos.
    if finished?, do: Sources.update_source(source, %{last_indexed_at: DateTime.utc_now()})
    DownloadingHelpers.enqueue_pending_download_tasks(source)

    result
  end

  # With a long pause between requests, it takes many minutes before a new source shows its first
  # video, and someone who's just added one is watching. So its newest few are read without the
  # pause. The index that follows is paced as usual and skips what's already here.
  defp take_first_look(source) do
    if is_nil(source.last_indexed_at) and Settings.get!(:extractor_sleep_interval_seconds) >= @long_pause and
         known_media_ids(source) == [] do
      result =
        source
        |> IndexPlan.urls()
        |> List.first()
        |> MediaCollection.get_media_attributes_for_collection(
          base_options(source) ++ [playlist_end: @first_look_videos],
          use_cookies: Sources.use_cookies?(source, :indexing),
          partial_ok: true,
          skip_sleep_interval: true
        )

      case result do
        {:ok, found} -> Enum.each(found, &create_media_item_and_enqueue_download(source, &1))
        {:partial, found, _errors} -> Enum.each(found, &create_media_item_and_enqueue_download(source, &1))
        # The index itself runs into the same thing and deals with it
        _error -> :ok
      end
    end
  end

  # yt-dlp errors that mean it was cut off (blocked, rate limited, network), so the
  # index didn't really reach the end. Anything else (one unavailable or members-only
  # video, a channel with no Shorts tab) still lets the index count as finished.
  defp interrupted_patterns do
    [
      ~r/confirm you.{1,3}re not a bot/i,
      ~r/HTTP Error (403|429|5\d\d)/i,
      ~r/unable to download (api|webpage|json)/i,
      ~r/timed out|connection (reset|refused|aborted)|temporary failure in name resolution/i,
      ~r/appears to have been moved or deleted/i
    ]
  end

  defp indexing_outcome({:ok, media_attributes}, _source), do: {media_attributes, true}

  defp indexing_outcome({:partial, media_attributes, error_output}, source) do
    interrupted? = Enum.any?(interrupted_patterns(), &Regex.match?(&1, error_output))

    Logger.warning(
      "Index of source #{source.id} had yt-dlp errors (#{if interrupted?, do: "cut off", else: "kept going"}): " <>
        tail(error_output)
    )

    {media_attributes, not interrupted?}
  end

  # Nothing new, and the only trouble is a tab the channel doesn't have: that's the end of it
  defp indexing_outcome({:error, message, _status} = error, source) when is_binary(message) do
    errors = Regex.scan(~r/^ERROR:.*$/m, message) |> List.flatten()

    if errors != [] and Enum.all?(errors, &(&1 =~ ~r/this channel does not have a \S+ tab/i)),
      do: {[], true},
      else: failed_outcome(error, source)
  end

  defp indexing_outcome(error, source), do: failed_outcome(error, source)

  defp failed_outcome(error, source) do
    Logger.error("Index of source #{source.id} failed: #{inspect(error) |> String.slice(0, 1000)}")

    {[], false}
  end

  defp tail(text) do
    if String.length(text) > 1000, do: String.slice(text, -1000, 1000), else: text
  end

  # With several URLs (a channel's tabs), a break (cutoff or known videos) should only
  # end the tab it happened in, not the whole run.
  defp break_per_input_options([_one]), do: []
  defp break_per_input_options(_urls), do: [:break_per_input]

  # The file follower is a GenServer that watches a file for new lines and
  # processes them. This works well, but we have to be resilliant to partially-written
  # lines (ie: you should gracefully fail if you can't parse a line).
  #
  # This works in-tandem with the normal (blocking) media indexing behaviour. When
  # the `setup_file_watcher_and_kickoff_indexing` method completes it'll return the
  # FULL result to the caller for parsing. Ideally, every item in the list will have already
  # been processed by the file follower, but if not, the caller handles creation
  # of any media items that were missed/initially failed.
  #
  # It attempts a graceful shutdown of the file follower after the indexing is done,
  # but the FileFollowerServer will also stop itself if it doesn't see any activity
  # for a sufficiently long time.
  defp setup_file_watcher_and_kickoff_indexing(source, opts) do
    was_forced = Keyword.get(opts, :was_forced, false)
    {:ok, pid} = FileFollowerServer.start_link()

    handler = fn filepath -> setup_file_follower_watcher(pid, filepath, source) end
    should_use_cookies = Sources.use_cookies?(source, :indexing)

    urls = IndexPlan.urls(source)

    command_opts =
      base_options(source) ++ build_download_archive_options(source, was_forced) ++ break_per_input_options(urls)

    runner_opts = [file_listener_handler: handler, use_cookies: should_use_cookies, partial_ok: true]
    url_arg = if length(urls) == 1, do: hd(urls), else: urls
    result = MediaCollection.get_media_attributes_for_collection(url_arg, command_opts, runner_opts)

    FileFollowerServer.stop(pid)

    result
  end

  defp base_options(source) do
    [output: DownloadOptionBuilder.build_output_path_for(source)] ++
      DownloadOptionBuilder.build_quality_options_for(source) ++ IndexPlan.read_options(source)
  end

  defp setup_file_follower_watcher(pid, filepath, source) do
    FileFollowerServer.watch_file(pid, filepath, fn line ->
      case Phoenix.json_library().decode(line) do
        {:ok, media_attrs} ->
          Logger.debug("FileFollowerServer Handler: Got media attributes: #{inspect(media_attrs)}")

          media_struct = YtDlpMedia.response_to_struct(media_attrs)
          create_media_item_and_enqueue_download(source, media_struct)

        err ->
          Logger.debug("FileFollowerServer Handler: Error decoding JSON: #{inspect(err)}")

          err
      end
    end)
  end

  defp create_media_item_and_enqueue_download(source, media_attrs) do
    # Reload because the source may have been updated during the (long-running) indexing process
    # and important settings like `download_media` may have changed.
    source = Repo.reload!(source)

    # Fold the availability policy and the prevented reason directly into the upsert attrs so
    # the insert/update is a single write rather than insert-then-update. This also halves the
    # number of FTS trigger fires during indexing (the tsvector trigger fires on every UPDATE).
    extra_attrs = AvailabilityPolicy.attrs(media_attrs.availability, source)

    case Media.create_media_item_from_backend_attrs(source, media_attrs, extra_attrs) do
      {:ok, %MediaItem{} = media_item} ->
        DownloadingHelpers.kickoff_download_if_pending(media_item)

      {:error, changeset} ->
        changeset
    end
  end

  # Find the difference between the current time and the last time the source was indexed
  defp calculate_job_offset_seconds(%Source{last_indexed_at: nil}), do: 0

  defp calculate_job_offset_seconds(source) do
    offset_seconds = DateTime.diff(DateTime.utc_now(), source.last_indexed_at, :second)
    index_frequency_seconds = source.index_frequency_minutes * 60

    max(0, index_frequency_seconds - offset_seconds)
  end

  # The download archive file works in tandem with --break-on-existing to stop
  # yt-dlp once we've hit media items we've already indexed. But we generate
  # this list with a bit of an offset so we do intentionally re-scan some media
  # items to pick up any recent changes (see `get_media_items_for_download_archive`).
  #
  # From there, we format the media IDs in the way that yt-dlp expects (ie: "<extractor> <media_id>")
  # and return the filepath to the caller.
  defp create_download_archive_file(source) do
    source
    |> get_media_items_for_download_archive()
    |> Enum.map(& &1.media_id)
    |> write_archive_file()
  end

  defp write_archive_file(media_ids) do
    tmpfile = FilesystemUtils.generate_metadata_tmpfile(:txt)
    archive_contents = Enum.map_join(media_ids, "\n", fn media_id -> "youtube #{media_id}" end)

    case File.write(tmpfile, archive_contents) do
      :ok -> tmpfile
      err -> err
    end
  end

  defp known_media_ids(source) do
    MediaQuery.new()
    |> where(^MediaQuery.for_source(source))
    |> select([mi], mi.media_id)
    |> Repo.all()
  end

  # Sorting by `uploaded_at` is important because we want to re-index the most recent
  # media items first but there is no guarantee of any correlation between ID and uploaded_at.
  #
  # The offset is important because we want to re-index some media items that we've
  # recently indexed to pick up on any changes. The limit is because we want this mechanism
  # to work even if, for example, the video we were using as a stopping point was deleted.
  # It's not a perfect system, but it should do well enough.
  #
  # The chosen limit and offset are arbitary, independent, and vibes-based. Feel free to
  # tweak as-needed
  #
  # A channel is read tab by tab and each tab stops at the first video in the archive, so
  # each kind (videos, shorts, livestreams) gets its own slice. Otherwise a busy Shorts tab
  # might have none of its videos in the archive and be read to the end.
  defp get_media_items_for_download_archive(source) do
    [
      dynamic([mi], fragment("coalesce(?, false)", mi.livestream)),
      dynamic(
        [mi],
        not fragment("coalesce(?, false)", mi.livestream) and fragment("coalesce(?, false)", mi.short_form_content)
      ),
      dynamic(
        [mi],
        not fragment("coalesce(?, false)", mi.livestream) and not fragment("coalesce(?, false)", mi.short_form_content)
      )
    ]
    |> Enum.flat_map(fn kind ->
      query =
        MediaQuery.new()
        |> where(^MediaQuery.for_source(source))
        |> where(^kind)

      # A kind with only a few videos (a channel's handful of livestreams) would have none
      # left after skipping 20, so its tab would never stop; skip at most half of them.
      skip = min(20, div(Repo.aggregate(query, :count), 2))

      query
      |> order_by(desc: :uploaded_at)
      |> limit(50)
      |> offset(^skip)
      |> Repo.all()
    end)
  end

  # The download archive isn't useful for playlists (since those are ordered arbitrarily)
  # and we don't want to use it if the indexing was forced by the user. In other words,
  # only create an archive for channels that are being indexed as part of their regular
  # indexing schedule. Until the first index has finished, the archive only skips
  # known videos (it doesn't stop at them).
  defp build_download_archive_options(%Source{collection_type: :playlist}, _was_forced), do: []
  defp build_download_archive_options(_source, true), do: []

  # The first index hasn't finished (it was cut off, or this is the first run). Skip
  # every video we already have without opening it, but don't stop at them: the run
  # carries on to the cutoff date or the end of the channel. On a first run there are
  # no videos yet, so there's nothing to skip.
  defp build_download_archive_options(%Source{last_indexed_at: nil} = source, _was_forced) do
    known_ids = known_media_ids(source)

    if known_ids == [] do
      []
    else
      [download_archive: write_archive_file(known_ids)]
    end
  end

  defp build_download_archive_options(source, _was_forced) do
    archive_file = create_download_archive_file(source)

    [:break_on_existing, download_archive: archive_file]
  end
end
