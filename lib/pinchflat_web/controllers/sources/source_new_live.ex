defmodule PinchflatWeb.Sources.SourceNewLive do
  @moduledoc """
  The Add source page. The form itself is `PinchflatWeb.Sources.SourceFormComponent`, which the
  setup wizard uses too.

  Query params:
    - prefill_url / prefill_name: used by Discovery's Accept button
    - template_id: "Add a source with these settings" from another source
  """

  use PinchflatWeb, :live_view

  alias Pinchflat.Repo
  alias Pinchflat.Profiles
  alias Pinchflat.Sources.Source
  alias PinchflatWeb.Sources.SourceFormComponent

  @impl true
  def mount(params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: "Add source",
       current_path: "/sources/new",
       profiles: Profiles.list_media_profiles() |> Enum.sort_by(& &1.id),
       template: load_template(params["template_id"]),
       url: params["prefill_url"],
       name: params["prefill_name"]
     ), layout: {PinchflatWeb.Layouts, :app}}
  end

  @impl true
  def handle_info({:source_added, source}, socket) do
    {:noreply,
     socket
     |> put_flash(:info, "Added #{source.custom_name}. Pinchfork is looking for its videos now.")
     |> push_navigate(to: ~p"/sources/#{source.id}")}
  end

  defp load_template(id) do
    case Integer.parse(to_string(id)) do
      {int_id, ""} -> Repo.get(Source, int_id)
      _ -> nil
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="mx-auto max-w-3xl">
      <.link navigate={~p"/sources"} class="mb-3 inline-flex items-center gap-1.5 text-sm text-muted hover:text-fg">
        <.icon name="hero-arrow-left" class="h-4 w-4" /> Sources
      </.link>
      <.page_header
        title="Add source"
        description="A source is a YouTube channel or playlist. Pinchfork downloads its videos and keeps up with new ones."
      />

      <div :if={@template} class="mb-4 rounded-lg border border-line bg-surface-2 px-4 py-3 text-sm text-muted">
        Settings are copied from <span class="font-medium text-fg">{@template.custom_name}</span>.
      </div>

      <.card :if={@profiles == []}>
        <.empty_state
          icon="hero-adjustments-horizontal"
          title="You need a media profile first"
          description="A profile decides quality and file naming. Create one, then come back to add a source."
        >
          <:actions>
            <.link href={~p"/media_profiles/new"}>
              <.button color="bg-primary">New profile</.button>
            </.link>
          </:actions>
        </.empty_state>
      </.card>

      <.live_component
        :if={@profiles != []}
        module={SourceFormComponent}
        id="source-form-component"
        profiles={@profiles}
        template={@template}
        url={@url}
        name={@name}
      >
        <:cancel>
          <.link
            navigate={~p"/sources"}
            class="inline-flex h-10 items-center rounded-lg px-4 text-sm font-semibold text-muted hover:text-fg"
          >
            Cancel
          </.link>
        </:cancel>
      </.live_component>
    </div>
    """
  end
end
