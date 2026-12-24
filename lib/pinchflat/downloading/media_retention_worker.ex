defmodule Pinchflat.Downloading.MediaRetentionWorker do
  @moduledoc false

  use Oban.Worker,
    queue: :local_data,
    unique: [period: :infinity, states: [:available, :scheduled, :retryable, :executing]],
    tags: ["media_item", "local_data"]

  use Pinchflat.Media.MediaQuery

  require Logger

  alias Pinchflat.Repo
  alias Pinchflat.Media
  alias Pinchflat.Media.FileSyncing

  @doc """
  Deletes media items that are past their retention date and prevents
  them from being re-downloaded.

  A source's start date never deletes anything: it decides what gets downloaded, and videos
  from before it that are already here stay.

  This worker is scheduled to run daily via the Oban Cron plugin.

  Returns :ok
  """
  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    # With the drive offline the files can't be deleted, but the videos would still be recorded
    # as removed and the files left behind for good. Tomorrow is soon enough.
    if FileSyncing.media_folder_available?() do
      cull_cullable_media_items()
    else
      Logger.warning("Not removing old videos: the downloads folder is empty or can't be reached")
    end

    :ok
  end

  defp cull_cullable_media_items do
    cullable_media =
      MediaQuery.new()
      |> MediaQuery.require_assoc(:source)
      |> where(^MediaQuery.cullable())
      |> Repo.all()

    Logger.info("Culling #{length(cullable_media)} media items past their retention date")

    Enum.each(cullable_media, fn media_item ->
      # Setting `prevent_download` does what it says on the tin, but `culled_at` is purely informational.
      # We don't actually do anything with that in terms of queries and it gets set to nil if the media item
      # gets re-downloaded.
      Media.delete_media_files(media_item, %{
        prevent_download: true,
        download_prevented_reason: "retention",
        culled_at: DateTime.utc_now()
      })
    end)
  end
end
