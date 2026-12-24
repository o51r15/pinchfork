defmodule PinchflatWeb.Sources.StatusLiveTest do
  use PinchflatWeb.ConnCase

  import Phoenix.LiveViewTest
  import Pinchflat.MediaFixtures
  import Pinchflat.SourcesFixtures

  alias Pinchflat.Repo
  alias Pinchflat.Sources.Source
  alias PinchflatWeb.Sources.StatusLive
  alias Pinchflat.SlowIndexing.SlowIndexingHelpers

  defp open(conn, source, part) do
    live_isolated(conn, StatusLive, session: %{"source_id" => source.id, "part" => part})
  end

  defp start_check(source, state) do
    {:ok, task} =
      Oban.Testing.with_testing_mode(:manual, fn ->
        SlowIndexingHelpers.kickoff_indexing_task(source, %{force: true})
      end)

    Oban.Job |> Repo.get!(task.job_id) |> Ecto.Changeset.change(state: state) |> Repo.update!()
  end

  test "the counts follow what happens", %{conn: conn} do
    source = source_fixture()
    {:ok, view, html} = open(conn, source, "summary")
    refute html =~ "Looking for videos"

    start_check(source, "executing")
    media_item_fixture(source_id: source.id)
    # What Oban's telemetry sends when a job starts
    PinchflatWeb.Endpoint.broadcast("job:state", "change", nil)
    Process.sleep(1_200)

    html = render(view)
    assert html =~ "Looking for videos"
    assert html =~ ~r/Downloaded<\/div>.{0,300}?>\s*1\s*</s
  end

  test "lists the jobs", %{conn: conn} do
    source = source_fixture()
    {:ok, _view, html} = open(conn, source, "jobs")
    assert html =~ "Nothing running or queued"

    start_check(source, "available")
    {:ok, _view, html} = open(conn, source, "jobs")
    assert html =~ "Looking for videos"
    assert html =~ "Queued"
  end

  test "copes with the source being deleted meanwhile", %{conn: conn} do
    source = source_fixture()
    {:ok, view, _html} = open(conn, source, "summary")

    Repo.delete!(Repo.get!(Source, source.id))
    send(view.pid, :refresh)

    refute render(view) =~ "Downloaded"
  end
end
