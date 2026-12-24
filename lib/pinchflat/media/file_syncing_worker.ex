defmodule Pinchflat.Media.FileSyncingWorker do
  @moduledoc false

  use Oban.Worker,
    queue: :local_data,
    tags: ["sources", "local_data"]

  alias __MODULE__
  alias Pinchflat.Repo
  alias Pinchflat.Tasks
  alias Pinchflat.Sources
  alias Pinchflat.Media.FileSyncing

  @doc """
  Starts the source file syncing worker.

  Returns {:ok, %Task{}} | {:error, %Ecto.Changeset{}}
  """
  def kickoff_with_task(source, job_args \\ %{}, opts \\ []) do
    %{id: source.id}
    |> Map.merge(job_args)
    |> FileSyncingWorker.new(opts)
    |> Tasks.create_job_with_task(source)
  end

  @doc """
  Makes a source's videos match the files on disk. Does nothing when the downloads folder is
  unavailable, or when most files are missing and the person hasn't confirmed that that's right
  (`confirmed: true`): much more likely the drive is offline than that they're all gone.

  Returns :ok | {:cancel, binary()}
  """
  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"id" => source_id} = args}) do
    source = Sources.get_source!(source_id)

    case {FileSyncing.check(source), args["confirmed"]} do
      {{:error, :folder_unavailable}, _} ->
        {:cancel, "The downloads folder is unavailable or empty"}

      {{:error, {:mostly_missing, counts}}, confirmed} when confirmed != true ->
        {:cancel, "#{counts.missing} of #{counts.downloaded} files are missing. Not changing anything unconfirmed"}

      _ ->
        FileSyncing.sync_file_presence_on_disk(Repo.preload(source, :media_items).media_items)

        :ok
    end
  end
end
