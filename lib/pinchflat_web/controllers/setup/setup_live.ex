defmodule PinchflatWeb.Setup.SetupLive do
  @moduledoc """
  Steps 2 to 6 of the setup wizard: storage check, YouTube access, first media profile,
  first source, done. Step 1 (the account) is `PinchflatWeb.Setup.SetupController`.
  """

  use PinchflatWeb, :live_view

  alias Pinchflat.Repo
  alias Pinchflat.Health
  alias Pinchflat.Profiles
  alias Pinchflat.Profiles.Presets
  alias Pinchflat.Utils.FilesystemUtils
  alias PinchflatWeb.UserAuth
  alias PinchflatWeb.Sources.SourceFormComponent

  @steps ~w(storage youtube profile source done)
  @cookie_max_bytes 1_000_000

  @impl true
  def mount(params, _session, socket) do
    # "done" is allowed after setup finishes, because reaching it is what finishes setup
    if UserAuth.setup_in_progress?() or params["step"] == "done" do
      {:ok,
       socket
       |> assign(page_title: "Set up Pinchfork", preset: "default")
       |> allow_upload(:cookies, accept: ~w(.txt), max_entries: 1, max_file_size: @cookie_max_bytes),
       layout: {PinchflatWeb.Layouts, :auth}}
    else
      {:ok, push_navigate(socket, to: ~p"/sources"), layout: {PinchflatWeb.Layouts, :auth}}
    end
  end

  @impl true
  def handle_params(%{"step" => step}, _uri, socket) when step in @steps do
    {:noreply, socket |> assign(:step, step) |> load_step(step)}
  end

  def handle_params(_params, _uri, socket) do
    {:noreply, push_patch(socket, to: ~p"/setup/storage")}
  end

  defp load_step(socket, "storage"), do: assign(socket, :checks, Health.folder_checks())

  defp load_step(socket, "youtube") do
    assign(socket,
      api_key: Settings.get!(:youtube_api_key) || "",
      cookies_present: FilesystemUtils.exists_and_nonempty?(cookies_path())
    )
  end

  defp load_step(socket, "profile") do
    assign(socket, presets: Presets.all(), existing_profiles: Profiles.list_media_profiles())
  end

  defp load_step(socket, "source") do
    assign(socket, profiles: Profiles.list_media_profiles() |> Enum.sort_by(& &1.id, :desc))
  end

  defp load_step(socket, "done") do
    Settings.set(onboarding: false)
    assign(socket, source_count: Repo.aggregate(Pinchflat.Sources.Source, :count, :id))
  end

  # Events

  @impl true
  def handle_event("save_youtube", %{"youtube" => %{"api_key" => key}}, socket) do
    Settings.set(youtube_api_key: blank_to_nil(key))

    consume_uploaded_entries(socket, :cookies, fn %{path: path}, _entry ->
      {:ok, FilesystemUtils.cp_p!(path, cookies_path())}
    end)

    {:noreply, push_patch(socket, to: ~p"/setup/profile")}
  end

  def handle_event("validate_youtube", _params, socket), do: {:noreply, socket}

  def handle_event("pick_preset", %{"key" => key}, socket) do
    {:noreply, assign(socket, :preset, key)}
  end

  def handle_event("create_profile", _params, socket) do
    preset = Presets.get(socket.assigns.preset) || Presets.get("default")

    case Profiles.create_media_profile(unique_name(preset.attrs)) do
      {:ok, _profile} ->
        {:noreply, push_patch(socket, to: ~p"/setup/source")}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, "That profile couldn't be created. Try another preset.")}
    end
  end

  @impl true
  def handle_info({:source_added, _source}, socket), do: {:noreply, push_patch(socket, to: ~p"/setup/done")}

  # Rendering

  @impl true
  def render(assigns) do
    ~H"""
    <.setup_steps current={step_index(@step)} />
    <section class="pf-card mt-5 flex flex-col p-7">
      {render_step(assigns)}
    </section>
    """
  end

  defp render_step(%{step: "storage"} = assigns) do
    ~H"""
    <h1 class="text-[22px] font-semibold tracking-tight text-fg">Storage check</h1>
    <p class="mt-1.5 text-sm leading-6 text-muted">
      <%= if Enum.all?(@checks, &(&1.state == :ok)) do %>
        Pinchfork can save to all of its folders.
      <% else %>
        Some of Pinchfork's folders need attention before you start.
      <% end %>
    </p>
    <ul class="mt-5 flex flex-col gap-2.5">
      <li :for={check <- @checks} id={"folder-#{check.key}"} class="rounded-lg border border-line px-3.5 py-3">
        <div class="flex items-center gap-3">
          <span class={["grid h-6 w-6 shrink-0 place-items-center rounded-full", check_class(check.state)]}>
            <.icon name={check_icon(check.state)} class="h-4 w-4" />
          </span>
          <div class="min-w-0 flex-1">
            <div class="text-sm font-medium text-fg">{check.name}</div>
            <div class="truncate font-mono text-xs text-muted">{Pinchflat.Platform.display_path(check.path)}</div>
          </div>
          <span class="text-right text-[13px] text-muted">{check.result}</span>
        </div>
        <p :if={check.advice} class="mt-2 text-[13px] leading-5 text-fg">{check.advice}</p>
      </li>
    </ul>
    <p :if={Enum.any?(@checks, &(&1.state != :ok))} class="mt-4 text-[13px] leading-5 text-muted">
      Fixed it? <.link patch={~p"/setup/storage"} class="text-accent hover:underline">Check again</.link>
    </p>
    <.step_nav next={~p"/setup/youtube"} />
    """
  end

  defp render_step(%{step: "youtube"} = assigns) do
    ~H"""
    <h1 class="text-[22px] font-semibold tracking-tight text-fg">YouTube access</h1>
    <p class="mt-1.5 text-sm leading-6 text-muted">
      Most people can skip this. Pinchfork works without it, and you can come back to it in Settings.
    </p>
    <.form for={%{}} as={:youtube} phx-change="validate_youtube" phx-submit="save_youtube" class="flex flex-col">
      <details open={@cookies_present or @uploads.cookies.entries != []} class="group mt-5 rounded-lg border border-line">
        <summary class={summary_class()}>
          <span class="flex-1">I want members-only or age-restricted videos</span>
          <.icon name="hero-chevron-down-mini" class="h-5 w-5 text-muted transition-transform group-open:rotate-180" />
        </summary>
        <div class="border-t border-line px-4 py-4">
          <p class="text-[13px] leading-5 text-muted">
            For those, Pinchfork needs a cookies file, which proves to YouTube who you are.
            <a href={cookies_guide_url()} target="_blank" rel="noopener" class="text-accent hover:underline">
              How to get one
            </a>
          </p>
          <div class="mt-3 flex flex-wrap items-center gap-3 rounded-lg border border-dashed border-line px-3.5 py-3">
            <span class="flex-1 text-[13px] text-muted">
              <%= cond do %>
                <% @uploads.cookies.entries != [] -> %>
                  {hd(@uploads.cookies.entries).client_name} is ready to save
                <% @cookies_present -> %>
                  A cookies file is already saved
                <% true -> %>
                  No file chosen
              <% end %>
            </span>
            <label class="inline-flex h-9 cursor-pointer items-center rounded-lg border border-line px-3 text-sm font-semibold text-fg hover:bg-surface-2">
              Choose cookies.txt <.live_file_input upload={@uploads.cookies} class="sr-only" />
            </label>
          </div>
          <p :for={err <- cookie_upload_errors(@uploads.cookies)} class="mt-2 text-sm text-bad">
            {upload_error_text(err)}
          </p>
        </div>
      </details>

      <details open={@api_key != ""} class="group mt-3 rounded-lg border border-line">
        <summary class={summary_class()}>
          <span class="flex-1">I have a YouTube API key</span>
          <.icon name="hero-chevron-down-mini" class="h-5 w-5 text-muted transition-transform group-open:rotate-180" />
        </summary>
        <div class="border-t border-line px-4 pb-4">
          <.input
            name="youtube[api_key]"
            id="youtube_api_key"
            value={@api_key}
            type="text"
            label="YouTube API key"
            placeholder="Paste the key"
            autocomplete="off"
            inputclass="font-mono"
          />
          <p class="mt-1.5 text-xs leading-5 text-muted">
            You can leave this out: Pinchfork finds new videos quickly without a key too. One only helps with channels that
            post a lot, and you can add it later in Settings. It's free from Google but takes some steps.
            <a href={api_key_guide_url()} target="_blank" rel="noopener" class="text-accent hover:underline">
              How to get one
            </a>
          </p>
        </div>
      </details>

      <.step_nav back={~p"/setup/storage"} submit_label="Continue" />
    </.form>
    """
  end

  defp render_step(%{step: "profile"} = assigns) do
    ~H"""
    <h1 class="text-[22px] font-semibold tracking-tight text-fg">Pick a starting profile</h1>
    <p class="mt-1.5 text-sm leading-6 text-muted">
      A profile decides video quality, subtitles and how files are named. You can fine-tune it later.
    </p>
    <p :if={@existing_profiles != []} class="mt-3 text-[13px] text-muted">
      You already have {length(@existing_profiles)} profile(s). You can add another or skip this step.
    </p>
    <div class="mt-5 grid grid-cols-1 gap-2.5 sm:grid-cols-2" role="radiogroup" aria-label="Profile presets">
      <button
        :for={preset <- @presets}
        type="button"
        role="radio"
        aria-checked={to_string(preset.key == @preset)}
        phx-click="pick_preset"
        phx-value-key={preset.key}
        class={[
          "rounded-xl border p-4 text-left transition-colors",
          if(preset.key == @preset, do: "border-accent bg-accent-soft", else: "border-line hover:bg-surface-2")
        ]}
      >
        <span class="block text-sm font-semibold text-fg">{preset.name}</span>
        <span class="mt-1 block text-xs leading-5 text-muted">{preset.summary}</span>
      </button>
    </div>
    <div class="mt-7 flex items-center gap-2">
      <.link
        patch={~p"/setup/youtube"}
        class="inline-flex h-10 items-center rounded-lg border border-line px-4 text-sm font-semibold text-fg hover:bg-surface-2"
      >
        Back
      </.link>
      <span class="flex-1"></span>
      <.link
        :if={@existing_profiles != []}
        patch={~p"/setup/source"}
        class="px-3 text-sm font-semibold text-muted hover:text-fg"
      >
        Skip
      </.link>
      <.button type="button" phx-click="create_profile" phx-disable-with="Creating…">Create profile</.button>
    </div>
    """
  end

  defp render_step(%{step: "source"} = assigns) do
    ~H"""
    <h1 class="text-[22px] font-semibold tracking-tight text-fg">Add your first source</h1>
    <p class="mt-1.5 text-sm leading-6 text-muted">
      A source is a YouTube channel or playlist that Pinchfork downloads from. You can add more any time.
    </p>
    <div :if={@profiles == []} class="mt-5 rounded-lg border border-line bg-surface-2 p-4 text-sm text-muted">
      You need a media profile first. <.link patch={~p"/setup/profile"} class="text-accent hover:underline">Create one</.link>.
    </div>
    <.live_component
      :if={@profiles != []}
      module={SourceFormComponent}
      id="setup-source-form"
      profiles={@profiles}
      api_key_path={~p"/setup/youtube"}
      compact
      class="mt-5"
    >
      <:cancel>
        <.link
          patch={~p"/setup/profile"}
          class="mr-auto inline-flex h-10 items-center rounded-lg border border-line px-4 text-sm font-semibold text-fg hover:bg-surface-2"
        >
          Back
        </.link>
        <.link patch={~p"/setup/done"} class="px-3 text-sm font-semibold text-muted hover:text-fg">Skip</.link>
      </:cancel>
    </.live_component>
    """
  end

  defp render_step(%{step: "done"} = assigns) do
    ~H"""
    <div class="flex flex-col items-center py-4 text-center">
      <span class="grid h-14 w-14 place-items-center rounded-full bg-accent-soft">
        <.icon name="hero-check" class="h-7 w-7 text-accent" />
      </span>
      <h1 class="mt-4 text-[22px] font-semibold tracking-tight text-fg">You're all set</h1>
      <p class="mt-1.5 max-w-sm text-sm leading-6 text-muted">
        <%= if @source_count > 0 do %>
          Pinchfork is looking for videos now. The first ones appear in a minute or two, and it carries on in the
          background, so you can close this page.
        <% else %>
          Add a channel or playlist from the Sources page whenever you're ready.
        <% end %>
      </p>
      <.link
        navigate={~p"/sources"}
        class="mt-6 inline-flex h-10 items-center rounded-lg bg-accent px-5 text-sm font-semibold text-onaccent hover:opacity-90"
      >
        Go to Sources
      </.link>
    </div>
    """
  end

  attr :back, :string, default: nil
  attr :skip, :string, default: nil
  attr :next, :string, default: nil
  attr :submit_label, :string, default: nil
  attr :submit_busy, :string, default: "Saving…"

  defp step_nav(assigns) do
    ~H"""
    <div class="mt-7 flex items-center gap-2">
      <.link
        :if={@back}
        patch={@back}
        class="inline-flex h-10 items-center rounded-lg border border-line px-4 text-sm font-semibold text-fg hover:bg-surface-2"
      >
        Back
      </.link>
      <span class="flex-1"></span>
      <.link :if={@skip} patch={@skip} class="px-3 text-sm font-semibold text-muted hover:text-fg">Skip</.link>
      <.link
        :if={@next}
        patch={@next}
        class="inline-flex h-10 items-center rounded-lg bg-accent px-4 text-sm font-semibold text-onaccent hover:opacity-90"
      >
        Continue
      </.link>
      <.button :if={@submit_label} phx-disable-with={@submit_busy}>{@submit_label}</.button>
    </div>
    """
  end

  # Helpers

  defp summary_class do
    "flex cursor-pointer select-none list-none items-center gap-3 px-4 py-3.5 text-sm font-medium text-fg [&::-webkit-details-marker]:hidden"
  end

  defp cookies_guide_url, do: "https://github.com/o51r15/pinchfork/wiki/YouTube-Cookies"
  defp api_key_guide_url, do: "https://github.com/o51r15/pinchfork/wiki/Generating-a-YouTube-API-key"

  defp check_class(:ok), do: "bg-ok/15 text-ok"
  defp check_class(:warn), do: "bg-warn/15 text-warn"
  defp check_class(:bad), do: "bg-bad/15 text-bad"

  defp check_icon(:ok), do: "hero-check-mini"
  defp check_icon(:warn), do: "hero-exclamation-triangle-mini"
  defp check_icon(:bad), do: "hero-x-mark-mini"

  defp step_index(step), do: Enum.find_index(@steps, &(&1 == step)) + 1

  # Profile names are free text, but two "Default"s would be confusing in menus
  defp unique_name(%{name: name} = attrs) do
    taken = MapSet.new(Profiles.list_media_profiles(), & &1.name)

    if MapSet.member?(taken, name) do
      suffix = Enum.find(2..99, &(not MapSet.member?(taken, "#{name} #{&1}")))
      %{attrs | name: "#{name} #{suffix}"}
    else
      attrs
    end
  end

  defp blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp blank_to_nil(_), do: nil

  defp cookie_upload_errors(upload) do
    entry_errors = Enum.flat_map(upload.entries, &upload_errors(upload, &1))
    Enum.uniq(upload_errors(upload) ++ entry_errors)
  end

  defp upload_error_text(:too_large), do: "That file is larger than 1 MB."
  defp upload_error_text(:not_accepted), do: "Choose a .txt file exported from your browser."
  defp upload_error_text(:too_many_files), do: "Choose one file."
  defp upload_error_text(other), do: "Upload failed (#{other})."

  defp cookies_path do
    Path.join(Application.get_env(:pinchflat, :extras_directory), "cookies.txt")
  end
end
