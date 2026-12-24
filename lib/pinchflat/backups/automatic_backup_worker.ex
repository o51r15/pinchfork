defmodule Pinchflat.Backups.AutomaticBackupWorker do
  @moduledoc """
  Makes a backup every day (Oban Cron), unless that's turned off on the Backup page. These are
  counted on their own, so they never push out one that was made by hand.
  """

  use Oban.Worker, queue: :local_data, max_attempts: 3, unique: [period: 3600], tags: ["local_data"]

  require Logger

  alias Pinchflat.Backups
  alias Pinchflat.Settings

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    cond do
      not Settings.get!(:automatic_backups) ->
        :ok

      Backups.directory_status() != :ok ->
        Logger.warning("No automatic backup: Pinchfork can't write to #{Backups.backup_dir()}")
        :ok

      true ->
        with {:ok, _filename} <- Backups.create_backup(:automatic), do: :ok
    end
  end
end
