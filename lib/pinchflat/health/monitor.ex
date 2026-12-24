defmodule Pinchflat.Health.Monitor do
  @moduledoc """
  Keeps an eye on the downloads folder: is it there, and does it have room? Every page shows a
  banner when it isn't fine, and downloads wait until it is.

  Checked once a minute in the background and remembered, because a page mustn't have to wait
  for a drive that has stopped answering.
  """

  use GenServer

  import Ecto.Query, warn: false

  require Logger

  alias Pinchflat.Repo
  alias Pinchflat.Health
  alias Pinchflat.Media.MediaItem
  alias Pinchflat.Media.FileSyncing

  @interval :timer.minutes(1)
  @timeout :timer.seconds(20)
  # Enough for one long video and for the database to keep working
  @minimum_free 5 * 1_000_000_000

  def start_link(_opts \\ []), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil) do
    if Application.get_env(:pinchflat, :env) != :test, do: send(self(), :check)

    {:ok, nil}
  end

  @impl true
  def handle_info(:check, state) do
    task = Task.async(fn -> check() end)

    # A network drive that's gone can block for minutes
    problem =
      case Task.yield(task, @timeout) || Task.shutdown(task, :brutal_kill) do
        {:ok, problem} -> problem
        _ -> :folder_unavailable
      end

    if problem != current_problem(), do: log_change(problem)
    remember(problem)
    Process.send_after(self(), :check, @interval)

    {:noreply, state}
  end

  # A late reply from a check that was given up on
  def handle_info(_message, state), do: {:noreply, state}

  @doc """
  What was wrong at the last check.

  Returns nil | :folder_unavailable | {:disk_full, free_bytes :: integer()} | {:disk_low, free_bytes :: integer()}
  """
  def current_problem, do: :persistent_term.get(__MODULE__, nil)

  @doc """
  Whether downloads can go ahead.

  Returns boolean()
  """
  def downloads_possible? do
    case current_problem() do
      :folder_unavailable -> false
      {:disk_full, _free} -> false
      _ -> true
    end
  end

  @doc """
  Looks at the downloads folder now. `:usage` replaces the disk's numbers (for tests).

  Returns the same as current_problem/0
  """
  def check(opts \\ []) do
    directory = Application.get_env(:pinchflat, :media_directory)
    usage = Keyword.get_lazy(opts, :usage, fn -> Health.disk_usage(directory) end)

    cond do
      # An empty folder is fine on a new install. With videos in the library it means the drive
      # isn't there, and downloading would fill up whatever is underneath.
      not FileSyncing.media_folder_available?() and any_downloaded?() -> :folder_unavailable
      usage == nil -> nil
      usage.free < @minimum_free -> {:disk_full, usage.free}
      Health.disk_state(usage) == :bad -> {:disk_low, usage.free}
      true -> nil
    end
  end

  @doc false
  def remember(problem), do: :persistent_term.put(__MODULE__, problem)

  defp any_downloaded?, do: Repo.exists?(from(m in MediaItem, where: not is_nil(m.media_filepath)))

  defp log_change(nil), do: Logger.info("The downloads folder is fine again")
  defp log_change(problem), do: Logger.warning("Problem with the downloads folder: #{inspect(problem)}")
end
