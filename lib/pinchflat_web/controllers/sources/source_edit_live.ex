defmodule PinchflatWeb.Sources.SourceEditLive do
  @moduledoc """
  Edit Source as cards, on the same save model as Settings: checked as you type, a save bar
  once something changed, Discard to go back. Everything is on the page, with a menu of the
  sections beside it.
  """

  use PinchflatWeb, :live_view

  import PinchflatWeb.Sources.SourceOptions, only: [field_errors: 1, select_control: 1, switch: 1]
  import Ecto.Query, only: [from: 2]

  alias Pinchflat.Repo
  alias Pinchflat.Sources
  alias Pinchflat.Sources.SourceLink
  alias Pinchflat.Sources.CollectionType
  alias PinchflatWeb.Sources.SourceOptions
  alias PinchflatWeb.Sources.SourceFormComponent
  alias Pinchflat.Profiles
  alias Pinchflat.Settings
  alias Pinchflat.Sources.Source
  alias Pinchflat.Media.MediaItem
  alias PinchflatWeb.Sources.SourceHTML

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    source = Sources.get_source!(id)

    {:ok,
     socket
     |> assign(
       page_title: "Edit #{source.custom_name}",
       current_path: "/sources",
       profiles: Profiles.list_media_profiles() |> Enum.sort_by(& &1.id),
       has_api_key: Settings.get!(:youtube_api_key) not in [nil, ""],
       default_client: SourceOptions.default_client()
     )
     |> reset(source), layout: {PinchflatWeb.Layouts, :app}}
  end

  defp reset(socket, source) do
    params = %{
      "cutoff_mode" => if(source.download_cutoff_date, do: "date", else: "all"),
      "min_duration" => SourceOptions.format_duration(source.min_duration_seconds),
      "max_duration" => SourceOptions.format_duration(source.max_duration_seconds)
    }

    socket
    |> assign(source: source, params: params, duration_errors: %{}, regex_matches: nil)
    |> assign_changeset(Sources.change_source(source, %{}))
    |> count_regex_matches(source.title_filter_regex)
  end

  defp assign_changeset(socket, changeset) do
    # Durations become *_seconds changes, so a typed duration shows up here too; a duration that
    # can't be read yet counts as a change so the bar stays up while it's being fixed
    dirty = changeset.changes != %{} or socket.assigns.duration_errors != %{}

    assign(socket, changeset: changeset, form: to_form(changeset, as: :source), dirty: dirty)
  end

  # Events

  @impl true
  def handle_event("validate", %{"source" => incoming}, socket) do
    {:noreply, apply_params(socket, socket.assigns.params |> Map.merge(incoming) |> restore_schedule(socket))}
  end

  def handle_event("set_cutoff", %{"days" => days}, socket) do
    date = Date.add(Date.utc_today(), -String.to_integer(days))

    params =
      Map.merge(socket.assigns.params, %{"cutoff_mode" => "date", "download_cutoff_date" => Date.to_iso8601(date)})

    {:noreply, apply_params(socket, params)}
  end

  def handle_event("use_profile_template", _params, socket) do
    profile_id = Phoenix.HTML.Form.input_value(socket.assigns.form, :media_profile_id)

    template =
      Enum.find_value(
        socket.assigns.profiles,
        "",
        &(to_string(&1.id) == to_string(profile_id) && &1.output_path_template)
      )

    {:noreply, apply_params(socket, Map.put(socket.assigns.params, "output_path_template_override", template))}
  end

  def handle_event("discard", _params, socket) do
    {:noreply, reset(socket, socket.assigns.source)}
  end

  def handle_event("save", %{"source" => incoming}, socket) do
    params = Map.merge(socket.assigns.params, incoming)
    {attrs, duration_errors} = to_attrs(params)
    attrs = tidy_link(attrs, socket.assigns.source)

    if duration_errors != %{} do
      {:noreply, apply_params(socket, params)}
    else
      case Sources.update_source(socket.assigns.source, attrs) do
        {:ok, source} ->
          source = Sources.get_source!(source.id)

          {:noreply,
           socket
           |> assign(page_title: "Edit #{source.custom_name}")
           |> reset(source)
           |> put_flash(:info, "Source saved.")}

        {:error, changeset} ->
          {:noreply,
           socket
           |> assign(params: params, duration_errors: %{})
           |> assign_changeset(Map.put(changeset, :action, :update))}
      end
    end
  end

  # Fast Indexing makes the regular check monthly. Without it, that's how long new videos would
  # take to show up, so switching it off goes back to the default.
  defp restore_schedule(params, socket) do
    switched_off? = fast_index_on?(socket.assigns.form) and params["fast_index"] in ["false", false]
    frequency = params["index_frequency_minutes"] || socket.assigns.source.index_frequency_minutes
    monthly = Source.index_frequency_when_fast_indexing()

    cond do
      params["fast_index"] in ["true", true] ->
        Map.delete(params, "index_frequency_minutes")

      switched_off? and to_string(frequency) == to_string(monthly) ->
        Map.put(params, "index_frequency_minutes", to_string(SourceHTML.default_index_frequency()))

      true ->
        params
    end
  end

  defp apply_params(socket, params) do
    {attrs, duration_errors} = to_attrs(params)

    changeset =
      socket.assigns.source
      |> Sources.change_source(attrs)
      |> Map.put(:action, :validate)

    socket
    |> assign(params: params, duration_errors: duration_errors)
    |> assign_changeset(changeset)
    |> count_regex_matches(if(changeset.errors[:title_filter_regex], do: nil, else: attrs["title_filter_regex"]))
  end

  # A new link can be written in all the ways the Add source page takes
  defp tidy_link(%{"original_url" => link} = attrs, %{original_url: current}) when link != current do
    case SourceLink.parse(link) do
      {:ok, url} -> Map.put(attrs, "original_url", url)
      _ -> attrs
    end
  end

  defp tidy_link(attrs, _source), do: attrs

  # Form params -> source attrs. Durations are typed as m:ss and stored as seconds.
  defp to_attrs(params) do
    {durations, errors} = SourceOptions.duration_attrs(params)

    attrs =
      params
      |> Map.drop(["cutoff_mode", "min_duration", "max_duration"])
      |> Map.merge(durations)
      |> then(fn attrs ->
        if params["cutoff_mode"] == "all", do: Map.put(attrs, "download_cutoff_date", nil), else: attrs
      end)

    {attrs, errors}
  end

  defp count_regex_matches(socket, regex) when regex in [nil, ""], do: assign(socket, regex_matches: nil)

  defp count_regex_matches(socket, regex) do
    source_id = socket.assigns.source.id

    {total, matching} =
      Repo.one(
        from m in MediaItem,
          where: m.source_id == ^source_id,
          select: {count(m.id), count(fragment("CASE WHEN ? ~ ? THEN 1 END", m.title, ^regex))}
      )

    assign(socket, regex_matches: {matching, total})
  rescue
    _ -> assign(socket, regex_matches: nil)
  end

  # Rendering

  @impl true
  def render(assigns) do
    ~H"""
    <div
      id="source-edit-page"
      class="mx-auto max-w-5xl"
      data-dirty={to_string(@dirty)}
      x-data
      x-on:beforeunload.window="if ($el.dataset.dirty === 'true') { $event.preventDefault(); $event.returnValue = '' }"
    >
      <.link
        href={~p"/sources/#{@source.id}"}
        class="mb-3 inline-flex items-center gap-1.5 text-sm text-muted hover:text-fg"
      >
        <.icon name="hero-arrow-left" class="h-4 w-4" /> {@source.custom_name}
      </.link>
      <.page_header
        title="Edit source"
        description="Changes to what's downloaded apply to new downloads, and from the next check for new videos."
      >
      </.page_header>

      <div class="flex items-start gap-8">
        <nav aria-label="Sections" class="sticky top-24 hidden w-48 shrink-0 lg:block" id="edit-menu">
          <a
            :for={{id, label, icon} <- sections()}
            href={"##{id}"}
            class="flex items-center gap-2.5 rounded-lg px-3 py-2 text-sm font-medium text-muted hover:bg-surface-2 hover:text-fg"
          >
            <.icon name={icon} class="h-4 w-4 shrink-0" /> {label}
          </a>
        </nav>
        <div class="min-w-0 flex-1">
          <.form for={@form} id="source-form" phx-change="validate" phx-submit="save" class="flex flex-col gap-6">
            <.card title="Basics" id="basics-card" class="scroll-mt-24">
              <.settings_row label="Name" for="source_custom_name" help="Used for folder names and in the library.">
                <input
                  type="text"
                  id="source_custom_name"
                  name={@form[:custom_name].name}
                  value={@form[:custom_name].value}
                  class="pf-input"
                  phx-debounce="250"
                />
                <.field_errors field={@form[:custom_name]} />
              </.settings_row>
              <.settings_row
                label="Link"
                for="source_original_url"
                help="Changing the link looks it up again when you save."
              >
                <input
                  type="text"
                  id="source_original_url"
                  name={@form[:original_url].name}
                  value={@form[:original_url].value}
                  class="pf-input font-mono text-sm"
                  spellcheck="false"
                  phx-debounce="400"
                />
                <.field_errors field={@form[:original_url]} />
              </.settings_row>
              <.settings_row
                :if={CollectionType.choosable?(@form[:original_url].value)}
                label="Type"
                for="source_collection_type"
                help="Worked out from the link. Change it only if Pinchfork got it wrong."
              >
                <.select_control
                  field={@form[:collection_type]}
                  options={[{"Channel", "channel"}, {"Playlist", "playlist"}]}
                />
              </.settings_row>
              <.settings_row label="Media profile" for="source_media_profile_id" help="Quality, subtitles and file naming.">
                <.select_control field={@form[:media_profile_id]} options={Enum.map(@profiles, &{&1.name, &1.id})} />
              </.settings_row>
              <.settings_row
                label="Monitored"
                for="source_download_media"
                help="When off, Pinchfork still lists new videos but downloads nothing new."
              >
                <.switch field={@form[:download_media]} />
              </.settings_row>
            </.card>

            <.card title="What to download" id="videos-card" class="scroll-mt-24">
              <.settings_row label="Videos from" help="Older videos aren't downloaded. Ones you already have are kept.">
                <div class="flex flex-wrap gap-2" role="radiogroup">
                  <label
                    :for={{value, label} <- [{"all", "Any date"}, {"date", "On or after a date"}]}
                    class="flex cursor-pointer items-center gap-2 rounded-lg border border-line px-3 py-2 text-sm has-[:checked]:border-accent has-[:checked]:bg-accent-soft"
                  >
                    <input
                      type="radio"
                      name="source[cutoff_mode]"
                      value={value}
                      checked={@params["cutoff_mode"] == value}
                      class="h-4 w-4 border-line bg-surface-2 text-accent focus:ring-0"
                    />
                    <span class="font-medium text-fg">{label}</span>
                  </label>
                </div>
                <div :if={@params["cutoff_mode"] == "date"} class="mt-3 flex flex-wrap items-center gap-2">
                  <input
                    type="date"
                    id="source_download_cutoff_date"
                    name={@form[:download_cutoff_date].name}
                    value={@form[:download_cutoff_date].value}
                    max={Date.to_iso8601(Date.utc_today())}
                    class="pf-input w-44"
                  />
                  <button type="button" phx-click="set_cutoff" phx-value-days="30" class={small_button()}>
                    Last 30 days
                  </button>
                  <button type="button" phx-click="set_cutoff" phx-value-days="365" class={small_button()}>
                    Last year
                  </button>
                </div>
                <p
                  :if={@params["cutoff_mode"] != "date" and @source.collection_type == :channel}
                  id="big-channel-warning"
                  class="mt-3 flex gap-2 text-xs leading-5 text-muted"
                >
                  <.icon name="hero-exclamation-triangle-mini" class="mt-0.5 h-4 w-4 shrink-0 text-warn" />
                  <span>
                    With any date, Pinchfork goes through every video on the channel, which can take hours or days for a big one.
                  </span>
                </p>
                <.field_errors field={@form[:download_cutoff_date]} />
              </.settings_row>
              <SourceOptions.availability_rows form={@form} />
            </.card>

            <SourceOptions.filters_card form={@form} params={@params} duration_errors={@duration_errors}>
              <p :if={@regex_matches} class="mt-1.5 text-[13px] text-muted" id="regex-matches">
                Matches <span class="tabular font-medium text-fg">{elem(@regex_matches, 0)}</span>
                of {elem(@regex_matches, 1)} videos found so far.
              </p>
            </SourceOptions.filters_card>

            <.card title="Checking for new videos" id="schedule-card" class="scroll-mt-24">
              <.settings_row
                label="Fast Indexing"
                for="source_fast_index"
                help="Finds new videos within minutes of their upload."
              >
                <:note><SourceFormComponent.api_key_note has_api_key={@has_api_key} /></:note>
                <.switch field={@form[:fast_index]} />
              </.settings_row>
              <.settings_row
                label="Check for new videos"
                for="source_index_frequency_minutes"
                help={
                  if fast_index_on?(@form),
                    do:
                      "Fast Indexing finds new videos in between, so going through the whole list once a month is enough.",
                    else: "How often Pinchfork looks. Default: daily."
                }
              >
                <.select_control
                  :if={!fast_index_on?(@form)}
                  field={@form[:index_frequency_minutes]}
                  options={SourceHTML.friendly_index_frequencies()}
                />
                <span :if={fast_index_on?(@form)} class="text-sm text-muted">Monthly</span>
              </.settings_row>
            </.card>

            <SourceOptions.retention_card form={@form} />

            <SourceOptions.files_card form={@form} profiles={@profiles} />

            <SourceOptions.access_card form={@form} default_client={@default_client} />
          </.form>

          <.card title="Delete source" class="mt-6 scroll-mt-24" id="danger-card">
            <div class="flex flex-wrap items-center justify-between gap-4 border-t border-line px-5 py-4">
              <p class="max-w-lg text-sm text-muted">Removes the source and its index. Downloaded files stay on disk.</p>
              <.link
                href={~p"/sources/#{@source.id}"}
                method="delete"
                data-confirm="Delete this source? Downloaded files stay on disk. This cannot be undone."
                class="inline-flex h-9 items-center rounded-lg border border-bad/40 px-4 text-sm font-semibold text-bad hover:bg-bad/10"
              >
                Delete source
              </.link>
            </div>
            <div class="flex flex-wrap items-center justify-between gap-4 border-t border-line px-5 py-4">
              <p class="max-w-lg text-sm text-muted">Removes the source and permanently deletes its downloaded files.</p>
              <.link
                href={~p"/sources/#{@source.id}?delete_files=true"}
                method="delete"
                data-confirm="Delete this source AND its downloaded files? This cannot be undone."
                class="inline-flex h-9 items-center rounded-lg bg-bad px-4 text-sm font-semibold text-[#ffffff] hover:bg-bad/90"
              >
                Delete source and files
              </.link>
            </div>
          </.card>

          <.save_bar form="source-form" dirty={@dirty} />
        </div>
      </div>
    </div>
    """
  end

  # Helpers

  defp small_button do
    "inline-flex h-8 items-center gap-1.5 rounded-lg border border-line px-3 text-[13px] font-semibold text-fg hover:bg-surface-2"
  end

  # In the order they're on the page
  defp sections do
    [
      {"basics-card", "Basics", "hero-identification-mini"},
      {"videos-card", "What to download", "hero-film-mini"},
      {"filters-card", "Filters", "hero-funnel-mini"},
      {"schedule-card", "Checking", "hero-clock-mini"},
      {"retention-card", "Storage", "hero-archive-box-mini"},
      {"files-card", "File names", "hero-document-text-mini"},
      {"access-card", "YouTube access", "hero-key-mini"},
      {"danger-card", "Delete", "hero-trash-mini"}
    ]
  end

  defp fast_index_on?(form), do: Phoenix.HTML.Form.normalize_value("checkbox", form[:fast_index].value)
end
