defmodule PinchflatWeb.Sources.StatusLive do
  @moduledoc """
  The parts of a source's page that change while Pinchfork works: what it's doing now with the
  counts (part "summary") and the list of background jobs (part "jobs").
  """

  use PinchflatWeb, :live_view
  use Pinchflat.Tasks.TasksQuery

  import PinchflatWeb.Sources.SourceHTML

  alias Pinchflat.Repo
  alias Pinchflat.Tasks
  alias Pinchflat.Sources.Source
  alias Pinchflat.Sources.SourceStats
  alias Pinchflat.Downloading.Progress
  alias PinchflatWeb.Helpers.LiveRefresh

  @states [:executing, :available, :scheduled, :retryable]
  @listed_jobs 50

  @impl true
  def mount(_params, %{"source_id" => source_id, "part" => part}, socket) do
    if connected?(socket), do: Progress.subscribe()

    {:ok, socket |> assign(part: part, source_id: source_id) |> LiveRefresh.attach() |> load()}
  end

  @impl true
  def handle_info(:refresh, socket), do: {:noreply, load(socket)}

  def handle_info(%{event: "progress", payload: %{media_item_id: id, percent: percent}}, socket) do
    case socket.assigns.downloading do
      %{id: ^id} -> {:noreply, assign(socket, percent: percent)}
      _ -> {:noreply, socket}
    end
  end

  # The source can be deleted while its page is open
  defp load(socket) do
    case Repo.get(Source, socket.assigns.source_id) do
      nil -> assign(socket, source: nil)
      source -> load_part(socket, Repo.preload(source, :media_profile), socket.assigns.part)
    end
  end

  defp load_part(socket, source, "summary") do
    counts = SourceStats.counts(source)
    downloading = downloading(source)

    assign(socket,
      source: source,
      counts: counts,
      skip_reasons: if(counts.skipped > 0, do: SourceStats.skip_reasons(source), else: []),
      checking: checking?(source),
      downloading: downloading,
      percent: downloading && Progress.get(downloading.id)
    )
  end

  defp load_part(socket, source, "jobs") do
    tasks = source |> Tasks.list_tasks_for(nil, @states) |> Repo.preload(:job)
    order = Enum.map(@states, &to_string/1)
    sorted = Enum.sort_by(tasks, &{Enum.find_index(order, fn state -> state == &1.job.state end), &1.job.scheduled_at})

    assign(socket, source: source, downloading: nil, tasks: Enum.take(sorted, @listed_jobs), task_count: length(tasks))
  end

  defp checking?(source) do
    TasksQuery.new()
    |> TasksQuery.join_job()
    |> where([t, _j], t.source_id == ^source.id)
    |> where(^TasksQuery.in_state("executing"))
    |> where([_t, j], like(j.worker, "%IndexingWorker"))
    |> Repo.exists?()
  end

  defp downloading(source) do
    TasksQuery.new()
    |> TasksQuery.join_job()
    |> join(:inner, [t, _j], mi in assoc(t, :media_item))
    |> where([_t, _j, mi], mi.source_id == ^source.id)
    |> where(^TasksQuery.in_state("executing"))
    |> exclude(:preload)
    |> order_by([_t, j, _mi], j.attempted_at)
    |> limit(1)
    |> select([_t, _j, mi], %{id: mi.id, title: mi.title})
    |> Repo.one()
  end

  @impl true
  def render(%{source: nil} = assigns), do: ~H""

  def render(%{part: "summary"} = assigns) do
    ~H"""
    <div>
      <div
        :if={@checking or @downloading}
        id="source-now"
        class="mt-6 flex flex-col gap-2 rounded-xl border border-accent/40 bg-accent-soft px-4 py-3 text-sm text-fg"
      >
        <div :if={@checking} class="flex items-center gap-2.5">
          <.icon name="hero-arrow-path-mini" class="h-4 w-4 shrink-0 animate-spin text-accent" /> Looking for videos…
        </div>
        <div :if={@downloading} class="flex items-center gap-2.5">
          <.icon name="hero-arrow-down-tray-mini" class="h-4 w-4 shrink-0 text-accent" />
          <span class="min-w-0 truncate">
            Downloading
            <.link href={~p"/sources/#{@source.id}/media/#{@downloading.id}"} class="font-medium hover:underline">
              {StringUtils.display_title(@downloading.title)}
            </.link>
          </span>
          <span class="tabular shrink-0 text-muted">{Progress.text(@percent)}</span>
        </div>
      </div>

      <div class="mt-6 grid grid-cols-2 gap-3 sm:grid-cols-3 lg:grid-cols-6" id="source-counts">
        <.count_card label="Videos" value={@counts.total} help="Found on YouTube" />
        <.count_card label="Downloaded" value={@counts.downloaded} help="On disk" class="text-ok" />
        <.count_card
          label="Waiting"
          value={@counts.pending + @counts.retrying}
          help={if @counts.retrying > 0, do: "#{@counts.retrying} will be tried again", else: "To be downloaded"}
          class={if @counts.pending > 0, do: "text-info", else: nil}
        />
        <.count_card
          label="Failed"
          value={@counts.failed}
          help="Couldn't be downloaded"
          class={if @counts.failed > 0, do: "text-bad", else: nil}
        />
        <div class="pf-card px-4 py-3" id="skipped-card">
          <div class="text-xs font-medium text-muted">Skipped</div>
          <div class="tabular mt-0.5 text-2xl font-semibold tracking-tight text-fg">
            <.localized_number number={@counts.skipped} />
          </div>
          <div :if={@skip_reasons == []} class="mt-0.5 text-[11px] leading-4 text-muted">Left out by your settings</div>
          <.skip_reason_list reasons={@skip_reasons} source={@source} />
        </div>
        <.count_card label="Turned off" value={@counts.prevented} help="By hand or by a script" />
      </div>
    </div>
    """
  end

  def render(%{part: "jobs"} = assigns) do
    ~H"""
    <section class="pf-card mt-6" x-data="{ open: false }" id="source-jobs">
      <button
        type="button"
        class="flex w-full items-center justify-between px-5 py-3.5 text-left"
        x-on:click="open = !open"
        x-bind:aria-expanded="open"
      >
        <span class="flex items-center gap-2 text-base font-semibold text-fg">
          Background jobs
          <.status_chip :if={@tasks != []} kind={:accent}>{@task_count}</.status_chip>
        </span>
        <.icon name="hero-chevron-down" class="h-4 w-4 text-muted transition-transform" x-bind:class="open && 'rotate-180'" />
      </button>
      <div x-show="open" x-cloak>
        <p :if={@tasks == []} class="border-t border-line px-5 py-4 text-sm text-muted">
          Nothing running or queued for this source.
        </p>
        <table :if={@tasks != []} class="w-full text-sm">
          <thead>
            <tr class="border-t border-line text-left text-xs font-medium uppercase tracking-wide text-muted">
              <th class="px-5 py-2 font-medium">Job</th>
              <th class="px-3 py-2 font-medium">State</th>
              <th class="px-5 py-2 font-medium">Scheduled</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={task <- @tasks} class="border-t border-line">
              <td class="px-5 py-2.5 text-fg">{job_label(task.job.worker)}</td>
              <td class="px-3 py-2.5">
                <.status_chip kind={job_state_kind(task.job.state)}>{job_state_label(task.job.state)}</.status_chip>
              </td>
              <td class="px-5 py-2.5 text-muted"><.datetime_in_zone datetime={task.job.scheduled_at} /></td>
            </tr>
          </tbody>
        </table>
        <p :if={@task_count > length(@tasks)} class="border-t border-line px-5 py-3 text-xs text-muted">
          And {@task_count - length(@tasks)} more.
        </p>
      </div>
    </section>
    """
  end
end
