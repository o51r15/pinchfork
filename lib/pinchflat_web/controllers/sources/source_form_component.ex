defmodule PinchflatWeb.Sources.SourceFormComponent do
  @moduledoc """
  The form that adds a source. On the Add source page it goes step by step: the channel, which
  videos, then quality and schedule. Everything has a default, so it can be added from any step
  once there's a channel. In the setup wizard, which has steps of its own, it's a single page
  with the basics. The rest of the settings are the Edit page's, from `SourceOptions`.

  All steps are in the page all the time and only one is visible, so nothing gets lost.

  Assigns:
    - profiles: the media profiles to choose from (at least one)
    - template: a source to copy settings from (optional)
    - url / name: to start with (optional)
    - compact: one page, with everything but the basics under "More options" (the setup wizard)
    - cancel (slot): what goes to the left of the submit button

  Sends `{:source_added, %Source{}}` to the LiveView it's in.
  """

  use PinchflatWeb, :live_component

  import PinchflatWeb.System.SystemHTML, only: [human_bytes: 1]

  alias Pinchflat.Sources
  alias Pinchflat.Settings
  alias Pinchflat.YtDlp.ErrorText
  alias Pinchflat.Sources.SourceLink
  alias Pinchflat.Sources.CollectionType
  alias Pinchflat.Sources.SizeEstimate
  alias Pinchflat.Sources.Source
  alias PinchflatWeb.Sources.SourceHTML
  alias PinchflatWeb.Sources.SourceOptions

  @recent_days 30
  # From here on "All videos" deserves a second look
  @many_videos 50

  # Settings copied from a template source. Identity fields (URL, name, ids) never are.
  @template_fields ~w(media_profile_id fast_index index_frequency_minutes cookie_behaviour download_media
    download_cutoff_date retention_period_days title_filter_regex output_path_template_override
    min_duration_seconds max_duration_seconds download_public_videos download_members_videos client_override)a

  # What `SourceOptions` edits, as attributes and as the form names them
  @option_fields ~w(download_public_videos download_members_videos title_filter_regex retention_period_days
    output_path_template_override cookie_behaviour client_override)a

  @steps [channel: "Channel", videos: "Videos", settings: "Settings"]

  @impl true
  def update(assigns, %{assigns: %{params: _}} = socket) do
    # The form is already in use, so keep what was typed
    {:ok, assign(socket, Map.take(assigns, [:profiles, :cancel]))}
  end

  def update(assigns, socket) do
    template = assigns[:template]

    params = %{
      "url" => assigns[:url] || "",
      "custom_name" => assigns[:name] || "",
      "media_profile_id" => to_string((template && template.media_profile_id) || hd(assigns.profiles).id),
      "mode" => template_mode(template),
      "cutoff_date" => to_string((template && template.download_cutoff_date) || ""),
      "fast_index" => to_string((template && template.fast_index) || false),
      "index_frequency_minutes" => to_string(template_frequency(template)),
      "min_duration" => SourceOptions.format_duration(template && template.min_duration_seconds),
      "max_duration" => SourceOptions.format_duration(template && template.max_duration_seconds)
    }

    socket =
      socket
      |> assign(
        id: assigns.id,
        profiles: assigns.profiles,
        template: template,
        cancel: assigns[:cancel] || [],
        class: assigns[:class],
        compact: assigns[:compact] || false,
        show_more: false,
        step: :channel,
        default_client: SourceOptions.default_client(),
        api_key_path: assigns[:api_key_path] || ~p"/settings/youtube"
      )
      |> assign(
        has_api_key: Settings.get!(:youtube_api_key) not in [nil, ""],
        pause: Settings.get!(:extractor_sleep_interval_seconds),
        params: params,
        lookup: :idle,
        counted: nil,
        looked_up_text: "",
        chosen_type: nil,
        auto_name: nil,
        mode_chosen: template != nil,
        errors: %{}
      )
      |> assign_options(params)

    {:ok, if(connected?(socket), do: look_up(socket, params["url"]), else: socket)}
  end

  # Events

  @impl true
  def handle_event("validate", %{"source" => incoming}, socket) do
    params = Map.merge(socket.assigns.params, incoming)
    mode_chosen = socket.assigns.mode_chosen or params["mode"] != socket.assigns.params["mode"]

    {:noreply,
     socket
     |> assign(params: params, errors: %{}, mode_chosen: mode_chosen)
     |> assign_options(params)
     |> look_up(params["url"])}
  end

  def handle_event("toggle_more", _params, socket), do: {:noreply, update(socket, :show_more, &(!&1))}

  def handle_event("use_profile_template", _params, socket) do
    profile = Enum.find(socket.assigns.profiles, &(to_string(&1.id) == socket.assigns.params["media_profile_id"]))
    params = Map.put(socket.assigns.params, "output_path_template_override", profile && profile.output_path_template)

    {:noreply, socket |> assign(params: params) |> assign_options(params)}
  end

  def handle_event("set_cutoff", %{"days" => days}, socket) do
    params = Map.merge(socket.assigns.params, %{"mode" => "date", "cutoff_date" => days_ago(String.to_integer(days))})

    {:noreply, assign(socket, params: params, mode_chosen: true)}
  end

  # From "that's a single video": its channel, or the playlist it was opened from
  def handle_event("use_link", %{"url" => url}, socket) do
    {:noreply, socket |> put_param("url", url) |> assign(errors: %{}) |> look_up(url)}
  end

  # "Not a playlist?": the lookup got it wrong, or they know better
  def handle_event("use_type", %{"type" => type}, %{assigns: %{lookup: {:ok, info}}} = socket)
      when type in ["channel", "playlist"] do
    type = String.to_existing_atom(type)

    {:noreply,
     socket
     |> cancel_async(:count)
     |> assign(chosen_type: type, counted: nil)
     |> show_lookup(Sources.lookup_as(info, type))}
  end

  def handle_event("use_type", _params, socket), do: {:noreply, socket}

  def handle_event("go_to_step", %{"step" => name}, socket) do
    step = Enum.find(Keyword.keys(@steps), &(to_string(&1) == name))

    # Backwards always, forwards only past steps that are in order
    if step_number(step) < step_number(socket.assigns.step),
      do: {:noreply, assign(socket, step: step, errors: %{})},
      else: {:noreply, go_forward(socket, step)}
  end

  # The Next button, and Enter in a text field
  def handle_event("save", %{"go" => "next", "source" => incoming}, socket) do
    params = Map.merge(socket.assigns.params, incoming)
    next = @steps |> Keyword.keys() |> Enum.at(step_number(socket.assigns.step))
    socket = socket |> assign(params: params) |> assign_options(params) |> look_up(params["url"])

    {:noreply, go_forward(socket, next)}
  end

  def handle_event("save", %{"source" => incoming}, socket) do
    params = Map.merge(socket.assigns.params, incoming)
    socket = socket |> assign(params: params) |> assign_options(params)

    with {:ok, url} <- link_to_add(params["url"]),
         :ok <- check_options(socket),
         {:ok, attrs} <- build_attrs(url, params, socket.assigns.template),
         attrs = put_chosen_type(attrs, socket.assigns.chosen_type),
         {:ok, source} <- Sources.create_source(attrs, source_details: already_looked_up(socket, url)) do
      send(self(), {:source_added, source})
      {:noreply, socket}
    else
      {:error, %Ecto.Changeset{} = changeset} -> {:noreply, show_errors(socket, changeset_errors(changeset))}
      {:error, errors} -> {:noreply, show_errors(socket, errors)}
    end
  end

  # Steps

  defp step_number(step), do: Enum.find_index(Keyword.keys(@steps), &(&1 == step)) + 1

  defp go_forward(socket, step) do
    with {:ok, _url} <- link_to_add(socket.assigns.params["url"]),
         :ok <- if(step == :settings, do: check_videos(socket), else: :ok) do
      assign(socket, step: step, errors: %{})
    else
      {:error, errors} -> show_errors(socket, errors)
    end
  end

  defp check_videos(socket) do
    with :ok <- check_options(socket),
         {:ok, _} <- mode_attrs(socket.assigns.params["mode"], socket.assigns.params["cutoff_date"]),
         do: :ok
  end

  # Goes to the step where the problem is
  defp show_errors(socket, errors) do
    step =
      cond do
        errors[:url] -> :channel
        errors[:cutoff_date] || errors[:videos] -> :videos
        true -> socket.assigns.step
      end

    assign(socket, step: step, errors: errors)
  end

  # Lookup

  defp look_up(%{assigns: %{looked_up_text: text}} = socket, text), do: socket

  defp look_up(socket, text) do
    socket =
      socket
      |> cancel_async(:lookup)
      |> cancel_async(:count)
      |> assign(looked_up_text: text, chosen_type: nil, counted: nil)

    case SourceLink.parse(text) do
      :empty ->
        assign(socket, lookup: :idle)

      {:error, message} ->
        assign(socket, lookup: {:invalid, message})

      {:ok, url} ->
        socket |> assign(lookup: :loading) |> start_async(:lookup, fn -> Sources.lookup_source(url) end)

      {:video, video_url, playlist_url} ->
        socket
        |> assign(lookup: {:video, playlist_url, :loading})
        |> start_async(:lookup, fn -> {:channel, Sources.lookup_channel_of_video(video_url)} end)
    end
  end

  @impl true
  def handle_async(:lookup, {:ok, {:ok, info}}, socket) do
    {:noreply, show_lookup(socket, info)}
  end

  def handle_async(:lookup, {:ok, {:error, message}}, socket) do
    {:noreply, assign(socket, lookup: {:error, message})}
  end

  def handle_async(:lookup, {:ok, {:channel, result}}, %{assigns: %{lookup: {:video, playlist_url, _}}} = socket) do
    channel =
      case result do
        {:ok, channel} -> channel
        _ -> nil
      end

    {:noreply, assign(socket, lookup: {:video, playlist_url, channel})}
  end

  def handle_async(:count, {:ok, {:ok, counted}}, socket), do: {:noreply, assign(socket, counted: counted)}

  # Stopped because something else was typed, which has its own lookup by now
  def handle_async(_name, {:exit, {:shutdown, :cancel}}, socket), do: {:noreply, socket}

  def handle_async(:lookup, _failed, socket) do
    {:noreply, assign(socket, lookup: {:error, "The lookup didn't finish."})}
  end

  # The count is a nicety, so do without it
  def handle_async(:count, _failed, socket), do: {:noreply, socket}

  defp show_lookup(socket, info) do
    socket
    |> assign(lookup: {:ok, info})
    |> fill_name(info.name)
    |> suggest_mode(info.type)
    |> start_async(:count, fn -> Sources.count_videos(info) end)
  end

  # Fills the name from the lookup unless the user has typed their own
  defp fill_name(socket, name) do
    if socket.assigns.params["custom_name"] in ["", nil, socket.assigns.auto_name],
      do: socket |> assign(auto_name: name) |> put_param("custom_name", name),
      else: socket
  end

  # Someone who adds a playlist wants what's in it. A channel can have thousands of videos, so
  # that starts with the recent ones.
  defp suggest_mode(%{assigns: %{mode_chosen: true}} = socket, _type), do: socket
  defp suggest_mode(socket, :playlist), do: put_param(socket, "mode", "all")
  defp suggest_mode(socket, _channel), do: put_param(socket, "mode", "recent")

  defp put_param(socket, key, value), do: assign(socket, params: Map.put(socket.assigns.params, key, value))

  # Options

  # A changeset of only the options, for the fields to show their values and what's wrong with them
  defp assign_options(socket, params) do
    {durations, duration_errors} = SourceOptions.duration_attrs(params)
    base = struct(Source, Map.take(socket.assigns.template || %{}, @option_fields))

    changeset =
      base
      |> Sources.change_source(params |> Map.take(option_params()) |> Map.merge(durations))
      |> Map.put(:action, :validate)

    assign(socket, options: to_form(changeset, as: :source), duration_errors: duration_errors)
  end

  defp check_options(%{assigns: %{options: options, duration_errors: duration_errors}} = socket) do
    wrong = Enum.filter(Keyword.keys(options.errors), &(&1 in [:max_duration_seconds | @option_fields]))
    video_fields = [:max_duration_seconds, :title_filter_regex]

    cond do
      duration_errors != %{} or Enum.any?(wrong, &(&1 in video_fields)) ->
        {:error, %{videos: true, general: general_text(socket)}}

      wrong != [] ->
        {:error, %{general: general_text(socket)}}

      true ->
        :ok
    end
  end

  defp general_text(%{assigns: %{compact: true, show_more: false}}),
    do: "Something under More options needs another look."

  defp general_text(_), do: "Something above needs another look."

  defp option_params, do: Enum.map(@option_fields, &to_string/1)

  # Building the source

  defp link_to_add(text) do
    case SourceLink.parse(text) do
      {:ok, url} -> {:ok, url}
      :empty -> {:error, %{url: "Paste a channel or playlist link."}}
      {:error, message} -> {:error, %{url: message}}
      {:video, _, _} -> {:error, %{url: "That's a single video. Pick its channel or playlist below."}}
    end
  end

  defp already_looked_up(socket, url) do
    case socket.assigns.lookup do
      {:ok, %{url: ^url} = info} -> info
      _ -> nil
    end
  end

  defp build_attrs(url, params, template) do
    with {:ok, mode_attrs} <- mode_attrs(params["mode"], params["cutoff_date"]) do
      attrs =
        template
        |> template_attrs()
        |> Map.merge(%{
          "original_url" => url,
          "custom_name" => blank_to_nil(params["custom_name"]),
          "media_profile_id" => params["media_profile_id"],
          "fast_index" => params["fast_index"] == "true",
          "index_frequency_minutes" => params["index_frequency_minutes"]
        })
        |> Map.merge(Map.take(params, option_params()))
        |> Map.merge(params |> SourceOptions.duration_attrs() |> elem(0))
        |> Map.merge(mode_attrs)

      {:ok, attrs}
    end
  end

  # Without one, creating the source works it out from the link
  defp put_chosen_type(attrs, nil), do: attrs
  defp put_chosen_type(attrs, type), do: Map.put(attrs, "collection_type", type)

  defp mode_attrs("recent", _), do: {:ok, %{"download_media" => true, "download_cutoff_date" => days_ago(@recent_days)}}
  defp mode_attrs("new", _), do: {:ok, %{"download_media" => true, "download_cutoff_date" => days_ago(0)}}
  defp mode_attrs("none", _), do: {:ok, %{"download_media" => false}}

  defp mode_attrs("date", date) do
    case Date.from_iso8601(date || "") do
      {:ok, date} -> {:ok, %{"download_media" => true, "download_cutoff_date" => date}}
      _ -> {:error, %{cutoff_date: "Pick a date."}}
    end
  end

  defp mode_attrs(_all, _), do: {:ok, %{"download_media" => true, "download_cutoff_date" => nil}}

  defp template_attrs(nil), do: %{}

  defp template_attrs(template) do
    template
    |> Map.take(@template_fields)
    |> Map.new(fn {key, value} -> {to_string(key), value} end)
  end

  # With Fast Indexing on, the stored one is the monthly catch-up and nobody's choice
  defp template_frequency(%{fast_index: false, index_frequency_minutes: minutes}), do: minutes
  defp template_frequency(_), do: SourceHTML.default_index_frequency()

  defp template_mode(nil), do: "recent"
  defp template_mode(%{download_media: false}), do: "none"
  defp template_mode(%{download_cutoff_date: %Date{}}), do: "date"
  defp template_mode(_), do: "all"

  defp changeset_errors(%Ecto.Changeset{errors: errors}) do
    Enum.reduce(errors, %{}, fn
      {:original_url, {"has already been taken", _}}, acc ->
        Map.put(acc, :url, "You already have this channel or playlist, with the same profile.")

      {:original_url, {"could not fetch source details from URL", opts}}, acc ->
        Map.put(acc, :url, not_found_text(opts[:error]))

      {:original_url, error}, acc ->
        Map.put(acc, :url, "Link #{translate_error(error)}")

      {:media_profile_id, _}, acc ->
        Map.put(acc, :media_profile_id, "Pick a media profile.")

      {field, error}, acc ->
        Map.put_new(acc, :general, "#{Phoenix.Naming.humanize(field)} #{translate_error(error)}")
    end)
  end

  defp not_found_text(message) do
    ErrorText.explain(
      message,
      "Pinchfork couldn't find a channel or playlist there. Open it on YouTube and copy its address."
    )
  end

  defp days_ago(days), do: Date.utc_today() |> Date.add(-days) |> Date.to_iso8601()

  defp blank_to_nil(value) do
    case String.trim(value || "") do
      "" -> nil
      trimmed -> trimmed
    end
  end

  # Rendering

  @impl true
  def render(assigns) do
    ~H"""
    <div class={@class}>
      <.form
        for={%{}}
        as={:source}
        id="source-form"
        phx-change="validate"
        phx-submit="save"
        phx-target={@myself}
        class="flex flex-col gap-6"
      >
        <.stepper :if={!@compact} step={@step} myself={@myself} />

        <div class={step_class(:channel, @step, @compact)} id="step-channel">
          <.card title="Channel or playlist">
            <div class="border-t border-line px-5 py-4">
              <label for="source_url" class="mb-1.5 block text-sm font-medium text-fg">Link or name</label>
              <input
                type="text"
                id="source_url"
                name="source[url]"
                value={@params["url"]}
                class="pf-input"
                placeholder="@veritasium, or a link from YouTube"
                autocomplete="off"
                autocapitalize="off"
                spellcheck="false"
                phx-debounce="600"
                autofocus
              />
              <p :if={@errors[:url]} class="mt-1.5 text-[13px] text-bad" role="alert">{@errors[:url]}</p>
              <.lookup_result lookup={@lookup} counted={@counted} myself={@myself} />
            </div>
            <div class="border-t border-line px-5 py-4">
              <label for="source_custom_name" class="mb-1.5 block text-sm font-medium text-fg">Name</label>
              <input
                type="text"
                id="source_custom_name"
                name="source[custom_name]"
                value={@params["custom_name"]}
                class="pf-input"
                placeholder="Filled in from YouTube"
                autocomplete="off"
                phx-debounce="250"
              />
              <p class="mt-1.5 text-xs text-muted">Used for folder names and in the library. Change it if you like.</p>
            </div>
          </.card>
        </div>

        <.chosen :if={!@compact and @step != :channel} step={@step} lookup={@lookup} counted={@counted} params={@params} />

        <div class={step_class(:videos, @step, @compact)} id="step-videos">
          <.card title="What to download">
            <fieldset class="border-t border-line px-5 py-4">
              <legend class="sr-only">What to download</legend>
              <div class="grid grid-cols-1 gap-2 sm:grid-cols-2">
                <label
                  :for={{value, title, help} <- download_modes()}
                  class="flex cursor-pointer gap-2.5 rounded-lg border border-line p-3 has-[:checked]:border-accent has-[:checked]:bg-accent-soft"
                >
                  <input
                    type="radio"
                    name="source[mode]"
                    value={value}
                    checked={@params["mode"] == value}
                    class="mt-0.5 h-4 w-4 border-line bg-surface-2 text-accent focus:ring-0"
                  />
                  <span>
                    <span class="block text-sm font-semibold text-fg">{title}</span>
                    <span class="block text-xs text-muted">{help}</span>
                  </span>
                </label>
              </div>
              <div :if={@params["mode"] == "date"} class="mt-3 flex flex-wrap items-center gap-2" id="cutoff-picker">
                <input
                  type="date"
                  id="source_cutoff_date"
                  name="source[cutoff_date]"
                  value={@params["cutoff_date"]}
                  max={days_ago(0)}
                  aria-label="Download videos from this date on"
                  class="pf-input w-44"
                />
                <button
                  :for={{days, label} <- [{90, "Last 3 months"}, {365, "Last year"}]}
                  type="button"
                  phx-click="set_cutoff"
                  phx-value-days={days}
                  phx-target={@myself}
                  class={small_button()}
                >
                  {label}
                </button>
                <p :if={@errors[:cutoff_date]} class="w-full text-[13px] text-bad" role="alert">{@errors[:cutoff_date]}</p>
              </div>
              <.everything_warning
                :if={@params["mode"] in ["all", "none"]}
                mode={@params["mode"]}
                lookup={@lookup}
                counted={@counted}
                pause={@pause}
                resolution={resolution(@profiles, @params)}
              />
            </fieldset>
          </.card>
          <div :if={!@compact} class="contents">
            <SourceOptions.filters_card form={@options} params={@params} duration_errors={@duration_errors} />
            <.card title="Kinds of videos" id="availability-card">
              <SourceOptions.availability_rows form={@options} />
            </.card>
          </div>
        </div>

        <div class={step_class(:settings, @step, @compact)} id="step-settings">
          <.card title="Quality and schedule">
            <div class="border-t border-line px-5 py-4">
              <label for="source_media_profile_id" class="mb-1.5 block text-sm font-medium text-fg">Media profile</label>
              <div class="relative max-w-md">
                <select id="source_media_profile_id" name="source[media_profile_id]" class="pf-input appearance-none pr-9">
                  {Phoenix.HTML.Form.options_for_select(Enum.map(@profiles, &{&1.name, &1.id}), @params["media_profile_id"])}
                </select>
                <.icon
                  name="hero-chevron-up-down-mini"
                  class="pointer-events-none absolute right-3 top-1/2 h-4 w-4 -translate-y-1/2 text-muted"
                />
              </div>
              <p class="mt-1.5 text-xs text-muted">Decides the quality, subtitles and file names.</p>
              <p :if={@errors[:media_profile_id]} class="mt-1.5 text-[13px] text-bad" role="alert">
                {@errors[:media_profile_id]}
              </p>
            </div>

            <div class="flex items-start justify-between gap-4 border-t border-line px-5 py-4">
              <div class="max-w-md">
                <label for="source_fast_index" class="text-sm font-medium text-fg">Fast Indexing</label>
                <p class="mt-1 text-[13px] leading-5 text-muted">
                  Checks for new videos every 10 minutes.
                </p>
                <.api_key_note has_api_key={@has_api_key} path={@api_key_path} />
              </div>
              <label class="relative mt-1 inline-flex shrink-0 cursor-pointer items-center">
                <input type="hidden" name="source[fast_index]" value="false" />
                <input
                  type="checkbox"
                  id="source_fast_index"
                  name="source[fast_index]"
                  value="true"
                  checked={@params["fast_index"] == "true"}
                  role="switch"
                  class="peer sr-only"
                />
                <span class="h-6 w-11 rounded-full bg-surface-3 transition-colors peer-checked:bg-accent peer-focus-visible:ring-2 peer-focus-visible:ring-accent/50">
                </span>
                <span class="absolute left-0.5 top-0.5 h-5 w-5 rounded-full bg-[#ffffff] shadow transition-transform peer-checked:translate-x-5">
                </span>
              </label>
            </div>

            <div :if={@params["fast_index"] != "true"} class="border-t border-line px-5 py-4" id="check-schedule">
              <label for="source_index_frequency_minutes" class="mb-1.5 block text-sm font-medium text-fg">
                Check for new videos
              </label>
              <div class="relative max-w-md">
                <select
                  id="source_index_frequency_minutes"
                  name="source[index_frequency_minutes]"
                  class="pf-input appearance-none pr-9"
                >
                  {Phoenix.HTML.Form.options_for_select(
                    SourceHTML.friendly_index_frequencies(),
                    @params["index_frequency_minutes"]
                  )}
                </select>
                <.icon
                  name="hero-chevron-up-down-mini"
                  class="pointer-events-none absolute right-3 top-1/2 h-4 w-4 -translate-y-1/2 text-muted"
                />
              </div>
              <p class="mt-1.5 text-xs text-muted">How often Pinchfork looks for new videos while Fast Indexing is off.</p>
            </div>
          </.card>

          <SourceOptions.retention_card :if={!@compact} form={@options} />

          <button
            type="button"
            phx-click="toggle_more"
            phx-target={@myself}
            id="toggle-more"
            aria-expanded={to_string(@show_more)}
            class="flex items-center gap-3 rounded-xl border border-line px-5 py-3.5 text-left hover:bg-surface-2"
          >
            <span class="flex-1">
              <span class="block text-sm font-semibold text-fg">More options</span>
              <span class="block text-[13px] leading-5 text-muted">
                <%= if @compact do %>
                  Filters, how long to keep videos, members-only videos, file names and cookies
                <% else %>
                  File names, cookies and video client
                <% end %>
              </span>
            </span>
            <.icon
              name={if @show_more, do: "hero-chevron-up-mini", else: "hero-chevron-down-mini"}
              class="h-5 w-5 text-muted"
            />
          </button>

          <div :if={@compact and @show_more} class="contents">
            <SourceOptions.filters_card form={@options} params={@params} duration_errors={@duration_errors} />
            <.card title="Kinds of videos" id="availability-card">
              <SourceOptions.availability_rows form={@options} />
            </.card>
            <SourceOptions.retention_card form={@options} />
          </div>
          <SourceOptions.files_card :if={@show_more} form={@options} profiles={@profiles} target={@myself} />
          <SourceOptions.access_card :if={@show_more} form={@options} default_client={@default_client} />
        </div>

        <p :if={@errors[:general]} class="text-sm text-bad" role="alert">{@errors[:general]}</p>

        <%!-- Enter in a text field presses the first submit button, so Next comes before Add --%>
        <div class="flex flex-wrap items-center justify-end gap-2" id="source-form-buttons">
          <button
            :if={!@compact and @step != :channel}
            type="button"
            phx-click="go_to_step"
            phx-value-step={if @step == :settings, do: "videos", else: "channel"}
            phx-target={@myself}
            class="mr-auto inline-flex h-10 items-center rounded-lg border border-line px-4 text-sm font-semibold text-fg hover:bg-surface-2"
          >
            Back
          </button>
          {render_slot(@cancel)}
          <button
            :if={!@compact and @step != :settings}
            type="submit"
            name="go"
            value="next"
            id="next-step"
            class={["order-last", primary_button()]}
          >
            Next <.icon name="hero-arrow-right-mini" class="h-4 w-4" />
          </button>
          <button
            :if={@compact or @step == :settings or match?({:ok, _}, @lookup)}
            type="submit"
            id="add-source"
            phx-disable-with="Adding…"
            title={if !@compact and @step != :settings, do: "Uses the usual settings for the rest"}
            class={
              if @compact or @step == :settings,
                do: primary_button(),
                else:
                  "inline-flex h-10 items-center gap-1.5 rounded-lg border border-line px-4 text-sm font-semibold text-fg hover:bg-surface-2"
            }
          >
            <.icon name="hero-plus-mini" class="h-4 w-4" />
            {if @compact or @step == :settings, do: "Add source", else: "Add now"}
          </button>
        </div>
      </.form>
    </div>
    """
  end

  defp step_class(step, current, compact), do: if(compact or step == current, do: "flex flex-col gap-6", else: "hidden")

  attr :step, :atom, required: true
  attr :myself, :any, required: true

  defp stepper(assigns) do
    assigns = assign(assigns, steps: Enum.with_index(@steps, 1), current: step_number(assigns.step))

    ~H"""
    <nav aria-label="Steps">
      <ol class="flex items-center gap-2" id="source-steps">
        <li :for={{{step, label}, number} <- @steps} class="flex min-w-0 flex-1 items-center gap-2">
          <button
            type="button"
            phx-click="go_to_step"
            phx-value-step={step}
            phx-target={@myself}
            aria-current={if number == @current, do: "step"}
            class={[
              "flex w-full min-w-0 items-center gap-2.5 border-t-2 pt-2.5 text-left",
              if(number <= @current, do: "border-accent", else: "border-line")
            ]}
          >
            <span class={[
              "grid h-6 w-6 shrink-0 place-items-center rounded-full text-xs font-semibold",
              if(number <= @current, do: "bg-accent text-onaccent", else: "bg-surface-3 text-muted")
            ]}>
              <.icon :if={number < @current} name="hero-check-mini" class="h-4 w-4" />
              {if number >= @current, do: number}
            </span>
            <span class={[
              "truncate text-sm font-semibold",
              if(number == @current, do: "text-fg", else: "hidden text-muted sm:inline")
            ]}>
              {label}
            </span>
          </button>
        </li>
      </ol>
    </nav>
    """
  end

  attr :step, :atom, required: true
  attr :lookup, :any, required: true
  attr :counted, :any, required: true
  attr :params, :map, required: true

  # What the later steps are about. Takes the focus when a step opens, which also scrolls up to it.
  defp chosen(assigns) do
    ~H"""
    <div
      id={"chosen-source-#{@step}"}
      tabindex="-1"
      phx-mounted={JS.focus()}
      class="flex scroll-mt-72 items-center gap-2.5 text-sm text-muted focus:outline-none"
    >
      <.icon name="hero-tv-mini" class="h-4 w-4 shrink-0" />
      <span class="truncate">
        <span class="font-semibold text-fg">{first_filled([@params["custom_name"], @params["url"]])}</span>
        <span :if={@counted}>· {count_text(@counted)}</span>
        <span :if={@lookup == :loading}>· looking it up…</span>
      </span>
    </div>
    """
  end

  defp first_filled(values), do: Enum.find(values, &(&1 not in [nil, ""]))

  defp primary_button do
    "inline-flex h-10 items-center gap-1.5 rounded-lg bg-accent px-5 text-sm font-semibold text-onaccent hover:opacity-90"
  end

  attr :has_api_key, :boolean, required: true
  attr :path, :string, default: "/settings/youtube"

  @doc """
  Says whether Fast Indexing uses an API key, with a link to add one. The link opens a new tab, so
  what's been filled in here stays.
  """
  def api_key_note(assigns) do
    ~H"""
    <p class="mt-1 text-[13px] leading-5 text-muted" id="api-key-note">
      <%= if @has_api_key do %>
        Uses your YouTube API key, so each check sees the newest 50 videos.
      <% else %>
        You don't need an API key. Each check sees the newest 15 videos; a key makes that 50, for channels that post a lot.
        <.link href={@path} target="_blank" class="font-medium text-accent hover:underline">Add a key</.link>
      <% end %>
    </p>
    """
  end

  attr :lookup, :any, required: true
  attr :counted, :any, required: true
  attr :myself, :any, required: true

  defp lookup_result(assigns) do
    ~H"""
    <div id="lookup-preview" class="mt-3" aria-live="polite">
      <%= case @lookup do %>
        <% :idle -> %>
          <p class="text-[13px] leading-5 text-muted">
            On YouTube, open the channel or playlist and copy the address, or type the name that starts with @.
          </p>
        <% :loading -> %>
          <div class="flex items-center gap-2.5 rounded-lg border border-line px-3.5 py-3 text-sm text-muted">
            <.icon name="hero-arrow-path" class="h-4 w-4 animate-spin" /> Looking it up on YouTube…
          </div>
        <% {:ok, info} -> %>
          <div class="flex items-center gap-3 rounded-lg border border-accent/40 bg-accent-soft px-3.5 py-3">
            <span class="grid h-9 w-9 shrink-0 place-items-center rounded-full bg-accent text-onaccent">
              <.icon name={if info.type == :channel, do: "hero-user", else: "hero-queue-list"} class="h-5 w-5" />
            </span>
            <div class="min-w-0 flex-1">
              <div class="truncate text-sm font-semibold text-fg">{info.name}</div>
              <div :if={@counted} class="text-xs text-muted" id="video-count">{count_text(@counted)}</div>
            </div>
            <.status_chip kind={:accent}>{if info.type == :channel, do: "Channel", else: "Playlist"}</.status_chip>
          </div>
          <p :if={CollectionType.choosable?(info.url)} class="mt-1.5 text-xs text-muted" id="type-choice">
            Not a {info.type}?
            <button
              type="button"
              phx-click="use_type"
              phx-value-type={other_type(info.type)}
              phx-target={@myself}
              class="font-medium text-accent hover:underline"
            >
              Add it as a {other_type(info.type)}
            </button>
          </p>
        <% {:video, playlist_url, channel} -> %>
          <div class="rounded-lg border border-warn/40 bg-warn/10 px-3.5 py-3 text-sm text-fg" id="video-link">
            <p>That's a single video. Pinchfork follows whole channels and playlists. Which one do you want?</p>
            <div class="mt-2.5 flex flex-wrap items-center gap-2">
              <span :if={channel == :loading} class="inline-flex items-center gap-2 text-muted">
                <.icon name="hero-arrow-path" class="h-4 w-4 animate-spin" /> Finding its channel…
              </span>
              <button
                :if={is_map(channel)}
                type="button"
                phx-click="use_link"
                phx-value-url={channel.url}
                phx-target={@myself}
                class={small_button("bg-surface")}
              >
                The channel: {channel.name}
              </button>
              <button
                :if={playlist_url}
                type="button"
                phx-click="use_link"
                phx-value-url={playlist_url}
                phx-target={@myself}
                class={small_button("bg-surface")}
              >
                The playlist it's in
              </button>
              <span :if={is_nil(channel) and is_nil(playlist_url)} class="text-muted">
                Its channel couldn't be found. Paste the channel's link instead.
              </span>
            </div>
          </div>
        <% {:invalid, message} -> %>
          <div class="flex items-start gap-2.5 rounded-lg border border-warn/40 bg-warn/10 px-3.5 py-3 text-sm text-fg">
            <.icon name="hero-exclamation-triangle" class="mt-0.5 h-4 w-4 shrink-0 text-warn" /> {message}
          </div>
        <% {:error, message} -> %>
          <div class="rounded-lg border border-bad/40 bg-bad/10 px-3.5 py-3 text-sm text-fg">
            <div class="flex items-start gap-2.5">
              <.icon name="hero-x-circle" class="mt-0.5 h-4 w-4 shrink-0 text-bad" /> {not_found_text(message)}
            </div>
            <details class="mt-1.5 pl-6 text-xs text-muted">
              <summary class="cursor-pointer select-none hover:text-fg">Show details</summary>
              <p class="mt-1 max-h-40 overflow-y-auto break-words font-mono">{message}</p>
            </details>
          </div>
      <% end %>
    </div>
    """
  end

  defp other_type(:channel), do: :playlist
  defp other_type(:playlist), do: :channel

  attr :mode, :string, required: true
  attr :lookup, :any, required: true
  attr :counted, :any, required: true
  attr :pause, :integer, required: true
  attr :resolution, :any, required: true

  # What "everything" means, once it's a lot or when that isn't known
  defp everything_warning(assigns) do
    ~H"""
    <div
      :if={(@counted && @counted.count >= many_videos()) || (is_nil(@counted) && match?({:ok, %{type: :channel}}, @lookup))}
      id="big-channel-warning"
      class="mt-3 flex gap-2.5 rounded-lg border border-warn/40 bg-warn/10 px-3.5 py-3 text-[13px] leading-5 text-fg"
    >
      <.icon name="hero-exclamation-triangle" class="mt-0.5 h-4 w-4 shrink-0 text-warn" />
      <div>
        <%= if @counted do %>
          <p class="font-semibold">
            {count_text(@counted)}{size_text(@counted, @resolution, @mode)}
          </p>
          <p :if={hours = SizeEstimate.hours(@counted.count, @pause)}>
            Going through them takes {if @counted.limited, do: "more than", else: "about"} {hours_text(hours)}, because
            Pinchfork works slowly so YouTube doesn't block you. It keeps going in the background, newest videos first.
          </p>
        <% else %>
          <p>
            A big channel can have thousands of videos, which take days to go through and a lot of disk space.
          </p>
        <% end %>
        <p>For a quicker start, pick Last 30 days. You can go further back later.</p>
      </div>
    </div>
    """
  end

  defp many_videos, do: @many_videos

  defp count_text(%{count: 1}), do: "1 video"
  defp count_text(%{count: count, limited: true}), do: "More than #{format_number(count)} videos"
  defp count_text(%{count: count}), do: "#{format_number(count)} videos"

  defp size_text(_counted, _resolution, "none"), do: ""

  defp size_text(counted, resolution, _all) do
    case SizeEstimate.bytes(counted, resolution) do
      nil -> ""
      bytes -> ", roughly #{bytes |> human_bytes() |> String.replace(".0 ", " ")}#{if counted.limited, do: " or more"}"
    end
  end

  defp hours_text(1), do: "an hour"
  defp hours_text(hours) when hours < 48, do: "#{hours} hours"
  defp hours_text(hours), do: "#{round(hours / 24)} days"

  defp resolution(profiles, params) do
    Enum.find_value(profiles, fn profile ->
      if to_string(profile.id) == params["media_profile_id"], do: profile.preferred_resolution
    end)
  end

  defp format_number(number) do
    number |> Integer.to_string() |> String.replace(~r/(?<=\d)(?=(\d{3})+$)/, ",")
  end

  defp download_modes do
    [
      {"recent", "Last #{@recent_days} days", "And everything new from now on"},
      {"new", "New videos only", "Uploaded from today on"},
      {"date", "From a date", "Uploaded on or after a date you pick"},
      {"all", "All videos", "Everything that's there, and everything new"},
      {"none", "Nothing yet", "Make a list of the videos and choose later"}
    ]
  end

  defp small_button(extra \\ nil) do
    [
      "inline-flex h-8 items-center gap-1.5 rounded-lg border border-line px-3 text-[13px] font-semibold text-fg hover:bg-surface-2",
      extra
    ]
  end
end
