defmodule Pinchflat.HousekeepingWorker do
  @moduledoc """
  Small jobs that keep things tidy, once a day and shortly after every start (Oban Cron and
  PostBootStartupTasks): leftover temporary files, lookups nobody asks about any more, and
  videos another program renamed or converted.
  """

  use Oban.Worker, queue: :local_data, max_attempts: 3, unique: [period: 600], tags: ["local_data"]

  require Logger

  alias Pinchflat.Utils.TempFiles
  alias Pinchflat.Downloading.StagingCleaner
  alias Pinchflat.Media.FileSyncing
  alias Pinchflat.FastIndexing.FailedLookup

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    FailedLookup.forget_old()

    removed =
      TempFiles.delete_older_than(hours: 24) + TempFiles.delete_unpacked_programs() + StagingCleaner.clean_leftovers()

    repaired = if FileSyncing.media_folder_available?(), do: FileSyncing.repair_all(), else: 0

    if removed + repaired > 0 do
      Logger.info("Housekeeping: deleted #{removed} old temporary files and folders, corrected #{repaired} video files")
    end

    :ok
  end
end
