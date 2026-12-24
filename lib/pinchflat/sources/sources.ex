defmodule Pinchflat.Sources do
  @moduledoc """
  The Sources context.
  """

  import Ecto.Query, warn: false
  use Pinchflat.Media.MediaQuery

  alias Pinchflat.Repo
  alias Pinchflat.Media
  alias Pinchflat.Tasks
  alias Pinchflat.Sources.Source
  alias Pinchflat.Media.AvailabilityPolicy
  alias Pinchflat.Profiles.MediaProfile
  alias Pinchflat.YtDlp.MediaCollection
  alias Pinchflat.Metadata.SourceMetadata
  alias Pinchflat.Utils.FilesystemUtils
  alias Pinchflat.Downloading.DownloadingHelpers
  alias Pinchflat.SlowIndexing.SlowIndexingHelpers
  alias Pinchflat.FastIndexing.FastIndexingHelpers
  alias Pinchflat.Metadata.SourceMetadataStorageWorker
  alias Pinchflat.Lifecycle.Notifications.Notifier

  @doc """
  Returns the relevant output path template for a source.
  Pulls from the source's override if present, otherwise uses the media profile's.

  Returns binary()
  """
  def output_path_template(source) do
    source = Repo.preload(source, :media_profile)
    media_profile = source.media_profile

    source.output_path_template_override || media_profile.output_path_template
  end

  @doc """
  Returns a boolean indicating whether or not cookies should be used for a given operation.

  Returns boolean()
  """
  def use_cookies?(source, operation) when operation in [:indexing, :downloading, :metadata, :error_recovery] do
    case source.cookie_behaviour do
      :disabled -> false
      :all_operations -> true
      # :metadata is included so that thumbnail fetches (which run as a separate yt-dlp call
      # after the main download) also carry cookies when needed. Without it, age-restricted
      # videos fail on the thumbnail step even though the main download succeeded — the
      # thumbnail fetch hits the age gate because it has no cookies attached.
      :when_needed -> operation in [:indexing, :error_recovery, :metadata]
    end
  end

  @doc """
  Returns the yt-dlp video client a source downloads with, and where that choice came from.

  - A source's own client always wins (`:source`).
  - Otherwise the default from Settings › YouTube Access, when it's turned on (`:default`).
    A default that can't carry cookies is NOT applied to a source that uses cookies (members-only
    videos or a cookie behaviour other than Disabled); that source keeps yt-dlp's automatic
    choice (`:automatic_cookies`) so its cookies keep working.
  - Otherwise yt-dlp's automatic choice (`:automatic`).

  Pass `setting: %Setting{}` to avoid reading the settings row again.

  Returns {String.t() | nil, :source | :default | :automatic | :automatic_cookies}
  """
  def effective_client(%Source{} = source, opts \\ []) do
    setting = Keyword.get_lazy(opts, :setting, &Pinchflat.Settings.record/0)

    cond do
      is_binary(source.client_override) ->
        {source.client_override, :source}

      not setting.default_client_enabled ->
        {nil, :automatic}

      Source.client_override_supports_cookies?(setting.default_client) or not uses_any_cookies?(source) ->
        {setting.default_client, :default}

      true ->
        {nil, :automatic_cookies}
    end
  end

  # Same test as Source's client/cookie check at save time
  defp uses_any_cookies?(source) do
    source.download_members_videos == true or source.cookie_behaviour != :disabled
  end

  @doc """
  Returns the list of sources. Returns [%Source{}, ...]
  """
  def list_sources do
    Repo.all(Source)
  end

  @doc """
  Returns the list of sources for a media_profile.

  Returns [%Source{}, ...]
  """
  def list_sources_for(%MediaProfile{} = media_profile) do
    Repo.all(from s in Source, where: s.media_profile_id == ^media_profile.id)
  end

  @doc """
  Gets a single source.

  Returns %Source{}. Raises `Ecto.NoResultsError` if the Source does not exist.
  """
  def get_source!(id), do: Repo.get!(Source, id)

  @doc """
  Creates a source. May attempt to pull additional source details from the
  original_url (if provided). Will attempt to start indexing the source's
  media if successfully inserted.

  Runs an initial `change_source` check to ensure most of the source is valid
  before making an expensive API call. Runs it through `Repo.insert` even
  though we know it's going to fail so it picks up any addl. database errors
  and fulfills our return contract.

  You can pass options to control the behavior of the function:
    - `run_post_commit_tasks` (default: true) - If false, the function will not
      enqueue any tasks in `commit_and_handle_tasks`.

  Returns {:ok, %Source{}} | {:error, %Ecto.Changeset{}}
  """
  def create_source(attrs, opts \\ []) do
    case change_source(%Source{}, attrs, :initial) do
      %Ecto.Changeset{valid?: true} ->
        %Source{}
        |> maybe_change_source_from_url(attrs, Keyword.get(opts, :source_details))
        |> maybe_change_indexing_frequency()
        |> commit_and_handle_tasks(opts)
        |> tap(fn
          {:ok, source} -> Notifier.notify(:source_added, "Source added", source.custom_name)
          _ -> nil
        end)

      changeset ->
        Repo.insert(changeset)
    end
  end

  @doc """
  Updates a source. May attempt to pull additional source details from the
  original_url (if changed). May attempt to start indexing the source's
  media if the indexing frequency has been changed.

  Existing indexing tasks will be cancelled if the indexing frequency has been
  changed (logic in `SlowIndexingHelpers.kickoff_indexing_task`)

  Runs an initial `change_source` check to ensure most of the source is valid
  before making an expensive API call. Runs it through `Repo.update` even
  though we know it's going to fail so it picks up any addl. database errors
  and fulfills our return contract.

  You can pass options to control the behavior of the function:
    - `run_post_commit_tasks` (default: true) - If false, the function will not
      enqueue any tasks in `commit_and_handle_tasks`.

  Returns {:ok, %Source{}} | {:error, %Ecto.Changeset{}}
  """
  def update_source(%Source{} = source, attrs, opts \\ []) do
    case change_source(source, attrs, :initial) do
      %Ecto.Changeset{valid?: true} ->
        source
        |> maybe_change_source_from_url(attrs)
        |> maybe_change_indexing_frequency()
        |> commit_and_handle_tasks(opts)

      changeset ->
        Repo.update(changeset)
    end
  end

  @doc """
  Deletes a source, its media items, and its associated tasks (of any state).
  Can optionally delete the source's media files.

  Returns {:ok, %Source{}} | {:error, %Ecto.Changeset{}}
  """
  def delete_source(%Source{} = source, opts \\ []) do
    delete_files = Keyword.get(opts, :delete_files, false)
    Tasks.delete_tasks_for(source)

    MediaQuery.new()
    |> where(^MediaQuery.for_source(source))
    |> Repo.all()
    |> Enum.each(fn media_item ->
      Media.delete_media_item(media_item, delete_files: delete_files)
    end)

    if delete_files do
      delete_source_files(source)
    end

    delete_internal_metadata_files(source)

    source
    |> Repo.delete()
    |> tap(fn
      {:ok, deleted} -> Notifier.notify(:source_removed, "Source removed", deleted.custom_name)
      _ -> nil
    end)
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking source changes.
  """
  def change_source(%Source{} = source, attrs \\ %{}, validation_stage \\ :pre_insert) do
    Source.changeset(source, attrs, validation_stage)
  end

  @doc """
  Looks up a channel or playlist URL with yt-dlp, without saving anything. Used to preview a
  source before adding it; the result can be passed to `create_source/2` as
  `source_details:` so the same lookup isn't run twice.

  Returns {:ok, %{type: :channel | :playlist, id: binary(), name: binary(), url: binary(),
  details: map()}} | {:error, binary()}
  """
  def lookup_source(url) do
    addl_opts = [skip_sleep_interval: true]

    case MediaCollection.get_source_details(url, [], addl_opts) do
      {:ok, details} ->
        type = if details.playlist_id == details.channel_id, do: :channel, else: :playlist

        {:ok,
         %{
           type: type,
           id: if(type == :channel, do: details.channel_id, else: details.playlist_id),
           name: if(type == :channel, do: details.channel_name, else: details.playlist_name),
           url: url,
           details: details
         }}

      {:error, message, _status} ->
        {:error, error_text(message)}

      {:error, message} ->
        {:error, error_text(message)}
    end
  end

  @doc """
  Finds the channel a single video is from, to offer that instead.

  Returns {:ok, %{name: binary(), url: binary()}} | {:error, binary()}
  """
  def lookup_channel_of_video(video_url) do
    case MediaCollection.get_source_details(video_url, [], skip_sleep_interval: true) do
      {:ok, %{channel_id: "UC" <> _ = id, channel_name: name}} ->
        {:ok, %{name: name, url: "https://www.youtube.com/channel/#{id}"}}

      {:ok, _} ->
        {:error, "The video has no channel"}

      {:error, message, _status} ->
        {:error, error_text(message)}

      {:error, message} ->
        {:error, error_text(message)}
    end
  end

  @doc """
  Counts what a looked-up channel or playlist has. A channel's own address leads to a page with
  its tabs, so its Videos tab is counted.

  Returns {:ok, map()} | {:error, any}. See `MediaCollection.count_media/2`.
  """
  def count_videos(%{type: type, url: url}) do
    url =
      if type == :channel and url =~ ~r{youtube\.com/(@[^/]+|(channel|c|user)/[^/]+)$}, do: url <> "/videos", else: url

    case MediaCollection.count_media(url) do
      {:ok, %{count: count} = counted} when count > 0 -> {:ok, counted}
      _ -> {:error, :unknown}
    end
  end

  defp error_text(message) when is_binary(message), do: String.trim(message)
  defp error_text(message), do: inspect(message)

  # NOTE: When operating in the ideal path, this effectively adds an API call
  # to the source creation/update process. Should be used only when needed.
  # `prefetched` is a lookup_source/1 result for this exact URL, which skips the call.
  defp maybe_change_source_from_url(%Source{} = source, attrs, prefetched \\ nil) do
    case change_source(source, attrs) do
      %Ecto.Changeset{changes: %{original_url: url}} = changeset ->
        case prefetched do
          %{url: ^url, details: details} -> add_source_details_by_collection_type(source, changeset, details)
          _ -> add_source_details_to_changeset(source, changeset)
        end

      changeset ->
        changeset
    end
  end

  defp delete_source_files(source) do
    mapped_struct = Map.from_struct(source)

    Source.filepath_attributes()
    |> Enum.map(fn field -> mapped_struct[field] end)
    |> Enum.filter(&is_binary/1)
    |> Enum.each(&FilesystemUtils.delete_file_and_remove_empty_directories/1)
  end

  defp delete_internal_metadata_files(source) do
    metadata = Repo.preload(source, :metadata).metadata || %SourceMetadata{}
    mapped_struct = Map.from_struct(metadata)

    SourceMetadata.filepath_attributes()
    |> Enum.map(fn field -> mapped_struct[field] end)
    |> Enum.filter(&is_binary/1)
    |> Enum.each(&FilesystemUtils.delete_file_and_remove_empty_directories/1)
  end

  defp add_source_details_to_changeset(source, changeset) do
    original_url = changeset.changes.original_url
    should_use_cookies = Ecto.Changeset.get_field(changeset, :cookie_behaviour) == :all_operations
    # Skipping sleep interval since this is UI blocking and we want to keep this as fast as possible
    addl_opts = [use_cookies: should_use_cookies, skip_sleep_interval: true]

    case MediaCollection.get_source_details(original_url, [], addl_opts) do
      {:ok, source_details} ->
        add_source_details_by_collection_type(source, changeset, source_details)

      err ->
        runner_error =
          case err do
            {:error, error_msg, _status_code} -> error_msg
            {:error, error_msg} -> error_msg
          end

        Ecto.Changeset.add_error(
          changeset,
          :original_url,
          "could not fetch source details from URL",
          error: runner_error
        )
    end
  end

  defp add_source_details_by_collection_type(source, changeset, source_details) do
    %Ecto.Changeset{changes: changes} = changeset

    # Use user-specified collection_type if provided, otherwise auto-detect.
    # Auto-detection uses playlist_id == channel_id heuristic which can fail on ARM
    # where yt-dlp returns different IDs for the same YouTube channel handle URL.
    effective_type =
      changes[:collection_type] ||
        if source_details.playlist_id == source_details.channel_id, do: :channel, else: :playlist

    collection_changes =
      if effective_type == :channel do
        %{
          collection_type: :channel,
          collection_id: source_details.channel_id,
          collection_name: source_details.channel_name
        }
      else
        %{
          collection_type: :playlist,
          collection_id: source_details.playlist_id,
          collection_name: source_details.playlist_name
        }
      end

    change_source(source, Map.merge(changes, collection_changes))
  end

  defp maybe_change_indexing_frequency(changeset) do
    fast_index = Ecto.Changeset.get_field(changeset, :fast_index)

    if fast_index do
      Ecto.Changeset.put_change(
        changeset,
        :index_frequency_minutes,
        Source.index_frequency_when_fast_indexing()
      )
    else
      changeset
    end
  end

  defp commit_and_handle_tasks(changeset, opts) do
    run_post_commit_tasks = Keyword.get(opts, :run_post_commit_tasks, true)

    case Repo.insert_or_update(changeset) do
      {:ok, %Source{} = source} ->
        maybe_reapply_availability(changeset, source)

        if run_post_commit_tasks do
          maybe_handle_media_tasks(changeset, source)
          maybe_run_indexing_task(changeset, source)
          maybe_run_metadata_storage_task(changeset, source)
        end

        {:ok, source}

      err ->
        err
    end
  end

  # The public and members-only switches also apply to videos found before the change
  defp maybe_reapply_availability(%{data: %{__meta__: %{state: :loaded}}, changes: changes}, source)
       when is_map_key(changes, :download_public_videos) or is_map_key(changes, :download_members_videos) do
    AvailabilityPolicy.reapply(source)
  end

  defp maybe_reapply_availability(_changeset, _source), do: :ok

  # If the source is new (ie: not persisted), do nothing
  defp maybe_handle_media_tasks(%{data: %{__meta__: %{state: state}}}, _source) when state != :loaded do
    :ok
  end

  # If the source is NOT new (ie: updated),
  # enqueue or dequeue media download tasks as necessary.
  defp maybe_handle_media_tasks(changeset, source) do
    current_changes = changeset.changes
    applied_changes = Ecto.Changeset.apply_changes(changeset)

    case {current_changes, applied_changes} do
      {%{download_media: true}, %{enabled: true}} ->
        DownloadingHelpers.enqueue_pending_download_tasks(source)

      {%{enabled: true}, %{download_media: true}} ->
        DownloadingHelpers.enqueue_pending_download_tasks(source)

      {%{download_media: false}, _} ->
        DownloadingHelpers.dequeue_pending_download_tasks(source)

      {%{enabled: false}, _} ->
        DownloadingHelpers.dequeue_pending_download_tasks(source)

      {changes, %{enabled: true}} when is_map_key(changes, :download_public_videos) ->
        DownloadingHelpers.enqueue_pending_download_tasks(source)

      {changes, %{enabled: true}} when is_map_key(changes, :download_members_videos) ->
        DownloadingHelpers.enqueue_pending_download_tasks(source)

      _ ->
        nil
    end

    :ok
  end

  defp maybe_run_indexing_task(changeset, source) do
    case changeset.data do
      %{__meta__: %{state: :built}} ->
        SlowIndexingHelpers.kickoff_indexing_task(source)

        if Ecto.Changeset.get_field(changeset, :fast_index) do
          FastIndexingHelpers.kickoff_indexing_task(source)
        end

      %{__meta__: %{state: :loaded}} ->
        maybe_update_slow_indexing_task(changeset, source)
        maybe_update_fast_indexing_task(changeset, source)
    end
  end

  defp maybe_run_metadata_storage_task(changeset, source) do
    case {changeset.data, changeset.changes} do
      {%{__meta__: %{state: :built}}, _} ->
        SourceMetadataStorageWorker.kickoff_with_task(source)

      {_, %{original_url: _}} ->
        SourceMetadataStorageWorker.kickoff_with_task(source)

      _ ->
        :ok
    end
  end

  defp maybe_update_slow_indexing_task(changeset, source) do
    current_changes = changeset.changes
    applied_changes = Ecto.Changeset.apply_changes(changeset)

    case {current_changes, applied_changes} do
      {%{index_frequency_minutes: mins}, %{enabled: true}} when mins > 0 ->
        SlowIndexingHelpers.kickoff_indexing_task(source)

      {%{enabled: true}, %{index_frequency_minutes: mins}} when mins > 0 ->
        SlowIndexingHelpers.kickoff_indexing_task(source)

      {%{index_frequency_minutes: _}, _} ->
        SlowIndexingHelpers.delete_indexing_tasks(source, include_executing: true)

      {%{enabled: false}, _} ->
        SlowIndexingHelpers.delete_indexing_tasks(source, include_executing: true)

      _ ->
        :ok
    end
  end

  defp maybe_update_fast_indexing_task(changeset, source) do
    current_changes = changeset.changes
    applied_changes = Ecto.Changeset.apply_changes(changeset)

    case {current_changes, applied_changes} do
      {%{fast_index: true}, %{enabled: true}} ->
        FastIndexingHelpers.kickoff_indexing_task(source)

      {%{enabled: true}, %{fast_index: true}} ->
        FastIndexingHelpers.kickoff_indexing_task(source)

      {%{fast_index: false}, _} ->
        Tasks.delete_pending_tasks_for(source, "FastIndexingWorker", include_executing: true)

      {%{enabled: false}, _} ->
        Tasks.delete_pending_tasks_for(source, "FastIndexingWorker", include_executing: true)

      _ ->
        :ok
    end
  end
end
