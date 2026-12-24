defmodule PinchflatWeb.Sources.SourceOptions do
  @moduledoc """
  The settings of a source that the Add source form and the Edit page share, so that both offer
  the same things in the same words. They take a `form` made from a source changeset. Durations
  are typed as m:ss, so those come from the plain `params`.
  """

  use PinchflatWeb, :html

  alias Pinchflat.Settings
  alias PinchflatWeb.Sources.SourceHTML

  attr :form, :any, required: true

  def availability_rows(assigns) do
    ~H"""
    <.settings_row
      label="Public videos"
      for="source_download_public_videos"
      help="Normal videos anyone can watch. Turning this off keeps the ones you already have."
    >
      <.switch field={@form[:download_public_videos]} />
    </.settings_row>
    <.settings_row
      label="Members-only videos"
      for="source_download_members_videos"
      help="Needs a cookies file from an account that's a member (Settings › YouTube Access). Turning this off keeps the ones you already have."
    >
      <.switch field={@form[:download_members_videos]} />
    </.settings_row>
    """
  end

  attr :form, :any, required: true
  attr :params, :map, required: true, doc: "min_duration and max_duration as typed"
  attr :duration_errors, :map, required: true
  slot :inner_block, doc: "goes below the title filter"

  def filters_card(assigns) do
    ~H"""
    <.card
      title="Filters"
      description="Only videos that pass every filter are downloaded."
      id="filters-card"
      class="scroll-mt-24"
    >
      <.settings_row
        label="Shortest video"
        for="source_min_duration"
        help="Skip anything shorter. Minutes and seconds, like 1:30. Empty for no limit."
      >
        <input
          type="text"
          id="source_min_duration"
          name="source[min_duration]"
          value={@params["min_duration"]}
          class="pf-input tabular w-32"
          placeholder="m:ss"
          phx-debounce="300"
        />
        <p :if={@duration_errors[:min_duration]} class="mt-1.5 text-[13px] text-bad">
          {@duration_errors[:min_duration]}
        </p>
      </.settings_row>
      <.settings_row
        label="Longest video"
        for="source_max_duration"
        help="Skip anything longer. Like 45:00 or 1:30:00. Empty for no limit."
      >
        <input
          type="text"
          id="source_max_duration"
          name="source[max_duration]"
          value={@params["max_duration"]}
          class="pf-input tabular w-32"
          placeholder="m:ss"
          phx-debounce="300"
        />
        <p :if={@duration_errors[:max_duration]} class="mt-1.5 text-[13px] text-bad">
          {@duration_errors[:max_duration]}
        </p>
        <.field_errors field={@form[:max_duration_seconds]} />
      </.settings_row>
      <.settings_row
        label="Title must match"
        for="source_title_filter_regex"
        help="Only download videos with this in the title, like tutorial. Put (?i) in front to ignore capitals. Regular expressions work too."
      >
        <input
          type="text"
          id="source_title_filter_regex"
          name={@form[:title_filter_regex].name}
          value={@form[:title_filter_regex].value}
          class="pf-input font-mono text-sm"
          placeholder="(?i)tutorial"
          spellcheck="false"
          phx-debounce="400"
        />
        <.field_errors field={@form[:title_filter_regex]} />
        {render_slot(@inner_block)}
      </.settings_row>
    </.card>
    """
  end

  attr :form, :any, required: true

  def retention_card(assigns) do
    ~H"""
    <.card title="Storage" id="retention-card" class="scroll-mt-24">
      <.settings_row
        label="Keep downloads for"
        for="source_retention_period_days"
        help="Delete downloaded files after this many days. Empty to keep them forever."
      >
        <div class="flex items-center gap-2">
          <input
            type="number"
            min="0"
            id="source_retention_period_days"
            name={@form[:retention_period_days].name}
            value={@form[:retention_period_days].value}
            class="pf-input tabular w-32"
            placeholder="Forever"
            phx-debounce="300"
          />
          <span class="text-sm text-muted">days</span>
        </div>
        <.field_errors field={@form[:retention_period_days]} />
      </.settings_row>
    </.card>
    """
  end

  attr :form, :any, required: true
  attr :profiles, :list, required: true
  attr :target, :any, default: nil

  def files_card(assigns) do
    ~H"""
    <.card title="File names" id="files-card" class="scroll-mt-24">
      <.settings_row
        label="File name template"
        for="source_output_path_template_override"
        help="Overrides the profile's template for this source only. Must end with .{{ ext }}. Empty to use the profile's."
      >
        <input
          type="text"
          id="source_output_path_template_override"
          name={@form[:output_path_template_override].name}
          value={@form[:output_path_template_override].value}
          class="pf-input font-mono text-xs"
          placeholder={profile_template(@profiles, @form)}
          spellcheck="false"
          phx-debounce="400"
        />
        <.field_errors field={@form[:output_path_template_override]} />
        <button type="button" phx-click="use_profile_template" phx-target={@target} class={[small_button(), "mt-2"]}>
          Start from the profile's template
        </button>
      </.settings_row>
    </.card>
    """
  end

  attr :form, :any, required: true
  attr :default_client, :string, required: true

  def access_card(assigns) do
    ~H"""
    <.card title="YouTube access" id="access-card" class="scroll-mt-24">
      <:actions>
        <.link
          href="https://github.com/o51r15/pinchfork/wiki/SABR-Bypass-and-PO-Tokens"
          target="_blank"
          class="inline-flex items-center gap-1 text-[13px] font-medium text-muted hover:text-fg"
        >
          Docs <.icon name="hero-arrow-top-right-on-square-mini" class="h-3.5 w-3.5" />
        </.link>
      </:actions>
      <.settings_row
        label="Use cookies"
        for="source_cookie_behaviour"
        help="The cookies file is in Settings › YouTube Access."
      >
        <.select_control field={@form[:cookie_behaviour]} options={cookie_options()} />
      </.settings_row>
      <.settings_row label="Video client" for="source_client_override" help={client_help(@default_client)}>
        <.select_control
          field={@form[:client_override]}
          options={SourceHTML.video_client_options(@form[:client_override].value, client_first_option(@default_client))}
        />
        <.field_errors field={@form[:client_override]} />
      </.settings_row>
    </.card>
    """
  end

  attr :field, Phoenix.HTML.FormField, required: true

  def field_errors(assigns) do
    ~H"""
    <p :for={msg <- Enum.map(@field.errors, &translate_error/1)} class="mt-1.5 text-[13px] text-bad" role="alert">{msg}</p>
    """
  end

  attr :field, Phoenix.HTML.FormField, required: true
  attr :options, :list, required: true

  def select_control(assigns) do
    ~H"""
    <div class="relative max-w-md">
      <select id={@field.id} name={@field.name} class="pf-input appearance-none pr-9">
        {Phoenix.HTML.Form.options_for_select(@options, @field.value)}
      </select>
      <.icon
        name="hero-chevron-up-down-mini"
        class="pointer-events-none absolute right-3 top-1/2 h-4 w-4 -translate-y-1/2 text-muted"
      />
    </div>
    """
  end

  attr :field, Phoenix.HTML.FormField, required: true

  def switch(assigns) do
    assigns = assign(assigns, :checked, Phoenix.HTML.Form.normalize_value("checkbox", assigns.field.value))

    ~H"""
    <label class="relative inline-flex cursor-pointer items-center">
      <input type="hidden" name={@field.name} value="false" />
      <input
        type="checkbox"
        id={@field.id}
        name={@field.name}
        value="true"
        checked={@checked}
        role="switch"
        class="peer sr-only"
      />
      <span class="h-6 w-11 rounded-full bg-surface-3 transition-colors peer-checked:bg-accent peer-focus-visible:ring-2 peer-focus-visible:ring-accent/50">
      </span>
      <span class="absolute left-0.5 top-0.5 h-5 w-5 rounded-full bg-[#ffffff] shadow transition-transform peer-checked:translate-x-5">
      </span>
    </label>
    """
  end

  # Values

  @doc """
  The default client from Settings › YouTube Access, or nil when it's turned off
  """
  def default_client do
    setting = Settings.record()
    if setting.default_client_enabled, do: setting.default_client
  end

  @doc """
  Turns the typed durations into attributes.

  Returns {%{"min_duration_seconds" => _, "max_duration_seconds" => _}, errors by field}
  """
  def duration_attrs(params) do
    {min, min_error} = parse_duration(params["min_duration"])
    {max, max_error} = parse_duration(params["max_duration"])

    errors = Map.reject(%{min_duration: min_error, max_duration: max_error}, fn {_, error} -> is_nil(error) end)

    {%{"min_duration_seconds" => min, "max_duration_seconds" => max}, errors}
  end

  @doc """
  Seconds as m:ss or h:mm:ss
  """
  def format_duration(nil), do: ""

  def format_duration(seconds) do
    {h, rest} = {div(seconds, 3600), rem(seconds, 3600)}
    {m, s} = {div(rest, 60), rem(rest, 60)}
    pad = &String.pad_leading(to_string(&1), 2, "0")

    if h > 0, do: "#{h}:#{pad.(m)}:#{pad.(s)}", else: "#{m}:#{pad.(s)}"
  end

  # Accepts "90" (seconds), "1:30", "1:02:03". Returns {seconds | nil, error | nil}
  defp parse_duration(value) do
    trimmed = String.trim(value || "")

    parts =
      trimmed
      |> String.split(":")
      |> Enum.map(&Integer.parse/1)

    cond do
      trimmed == "" -> {nil, nil}
      Enum.all?(parts, &match?({_, ""}, &1)) and length(parts) <= 3 -> {to_seconds(Enum.map(parts, &elem(&1, 0))), nil}
      true -> {nil, "Use minutes and seconds, like 1:30."}
    end
  end

  defp to_seconds(parts), do: Enum.reduce(parts, 0, fn part, acc -> acc * 60 + part end)

  defp client_first_option(nil), do: {"Automatic (recommended)", ""}
  defp client_first_option(chain), do: {"Use the default (#{SourceHTML.video_client_text(chain)})", ""}

  defp client_help(nil), do: "Change it only when downloads fail. Automatic works for most sources."

  defp client_help(_chain),
    do:
      "Settings › YouTube Access sets a default for every source. Choose a client here only if this source needs a different one."

  defp profile_template(profiles, form) do
    id = to_string(form[:media_profile_id].value)
    Enum.find_value(profiles, "", &(to_string(&1.id) == id && &1.output_path_template))
  end

  defp cookie_options do
    [
      {"Never", :disabled},
      {"Only when a video needs them", :when_needed},
      {"For everything, including checking for videos", :all_operations}
    ]
  end

  defp small_button do
    "inline-flex h-8 items-center gap-1.5 rounded-lg border border-line px-3 text-[13px] font-semibold text-fg hover:bg-surface-2"
  end
end
