defmodule PinchflatWeb.Sources.YearGroupLiveTest do
  use PinchflatWeb.ConnCase

  import Ecto.Query
  import Phoenix.LiveViewTest
  import Pinchflat.ProfilesFixtures
  import Pinchflat.MediaFixtures
  import Pinchflat.SourcesFixtures

  alias Pinchflat.Repo
  alias Pinchflat.Downloading.Progress
  alias Pinchflat.Downloading.MediaDownloadWorker
  alias Pinchflat.SlowIndexing.SlowIndexingHelpers
  alias PinchflatWeb.Sources.YearGroupLive

  defp open(conn, source), do: live_isolated(conn, YearGroupLive, session: %{"source_id" => source.id})

  test "a year with one video says 1 video, not 1 videos", %{conn: conn} do
    source = source_fixture()
    media_item_fixture(source_id: source.id, uploaded_at: ~U[2024-05-01 00:00:00Z])

    {:ok, _view, html} = open(conn, source)

    assert html =~ ~r/>\s*1\s*<\/span>\s*video\s*</
    refute html =~ ~r/>\s*1\s*<\/span>\s*videos/
  end

  test "counts and the page size are labelled", %{conn: conn} do
    source = source_fixture()

    for day <- 1..3 do
      media_item_fixture(
        source_id: source.id,
        uploaded_at: DateTime.new!(~D[2024-05-01], ~T[00:00:00]) |> DateTime.add(day, :day)
      )
    end

    {:ok, view, html} = open(conn, source)

    assert html =~ "videos"
    assert html =~ "downloaded"
    # The newest year is open, so its page-size picker shows, with a label
    assert has_element?(view, ~s(label[for="page-size-2024"]), "Show")
    assert has_element?(view, "#page-size-2024 option[value=\"all\"]")
  end

  test "the date opens the video too, not only the title", %{conn: conn} do
    source = source_fixture()
    item = media_item_fixture(source_id: source.id, title: "A video", uploaded_at: ~U[2024-05-01 00:00:00Z])

    {:ok, view, _html} = open(conn, source)

    path = "/sources/#{source.id}/media/#{item.id}"
    assert has_element?(view, ~s(td a[href="#{path}"]), "1 May")
    assert has_element?(view, ~s(td a[href="#{path}"]), "A video")
  end

  test "a video whose title is invisible still has something to click", %{conn: conn} do
    source = source_fixture()
    item = media_item_fixture(source_id: source.id, title: "\u3164", uploaded_at: ~U[2024-05-01 00:00:00Z])

    {:ok, view, _html} = open(conn, source)

    assert has_element?(view, ~s(td a[href="/sources/#{source.id}/media/#{item.id}"]), "(no title)")
  end

  test "a video that failed for good says Failed, not Turned off", %{conn: conn} do
    source = source_fixture()

    item =
      media_item_fixture(
        source_id: source.id,
        media_filepath: nil,
        uploaded_at: ~U[2024-05-01 00:00:00Z],
        prevent_download: true,
        download_prevented_reason: "permanent_error",
        error_type: "permanent",
        last_error: "ERROR: [youtube] abc: Private video"
      )

    {:ok, _view, html} = open(conn, source)
    assert html =~ "Failed"
    refute html =~ "Turned off"

    Repo.update!(Ecto.Changeset.change(item, download_prevented_reason: "manual", error_type: nil))
    {:ok, _view, html} = open(conn, source)
    assert html =~ "Turned off"
  end

  describe "with nothing to list" do
    test "says it hasn't looked yet", %{conn: conn} do
      {:ok, _view, html} = open(conn, source_fixture())
      assert html =~ "No videos yet"
    end

    test "says it's looking, and lists the first video as soon as it's there", %{conn: conn} do
      source = source_fixture()

      Oban.Testing.with_testing_mode(:manual, fn ->
        SlowIndexingHelpers.kickoff_indexing_task(source, %{force: true})
      end)

      {:ok, view, html} = open(conn, source)
      assert html =~ "Looking for videos"

      item = media_item_fixture(source_id: source.id)
      send(view.pid, :refresh)

      assert render(view) =~ item.title
    end

    test "says why everything was skipped and can show it", %{conn: conn} do
      profile = media_profile_fixture(shorts_behaviour: :exclude)
      source = source_fixture(media_profile_id: profile.id)
      item = media_item_fixture(source_id: source.id, media_filepath: nil, short_form_content: true)

      {:ok, view, html} = open(conn, source)
      assert html =~ "Found 1 video, but your settings skip it"
      assert html =~ "1 Short"

      assert view |> element("#toggle-excluded") |> render_click() =~ item.title
    end

    test "says what was looked for when nothing was found", %{conn: conn} do
      profile = media_profile_fixture(shorts_behaviour: :exclude, livestream_behaviour: :include)

      source =
        source_fixture(
          collection_type: :channel,
          media_profile_id: profile.id,
          last_indexed_at: now(),
          download_cutoff_date: ~D[2026-01-05]
        )

      {:ok, _view, html} = open(conn, source)
      assert html =~ "nothing from 5 January 2026 or later"
      assert html =~ "Shorts aren&#39;t looked at"
    end
  end

  test "shows how far a download is", %{conn: conn} do
    source = source_fixture()

    item =
      media_item_fixture(
        source_id: source.id,
        media_filepath: nil,
        short_form_content: false,
        livestream: false,
        uploaded_at: now()
      )

    {:ok, task} =
      Oban.Testing.with_testing_mode(:manual, fn -> MediaDownloadWorker.kickoff_with_task(item, %{}) end)

    {:ok, view, html} = open(conn, source)
    assert html =~ "Waiting"

    Repo.update_all(from(j in Oban.Job, where: j.id == ^task.job_id), set: [state: "executing"])
    send(view.pid, :refresh)
    assert render(view) =~ "Downloading · starting"

    Progress.update(item.id, 42.4)
    assert render(view) =~ "Downloading · 42%"
    Progress.clear(item.id)
  end

  test "the eye button turns a video off", %{conn: conn} do
    source = source_fixture()
    item = media_item_fixture(source_id: source.id, uploaded_at: ~U[2024-05-01 00:00:00Z])
    {:ok, view, _html} = open(conn, source)

    view |> element(~s(button[phx-value-id="#{item.id}"])) |> render_click()

    item = Repo.reload!(item)
    assert item.prevent_download
    assert item.download_prevented_reason == "manual"
    # The fixture is already downloaded, so it stays "Downloaded"; the button flips.
    assert render(view) =~ "Turn downloading on for this video"
  end

  describe "the source's length and title filters" do
    defp undownloaded(source, attrs) do
      media_item_fixture(
        Map.merge(
          %{
            source_id: source.id,
            media_filepath: nil,
            short_form_content: false,
            livestream: false,
            uploaded_at: ~U[2026-09-25 00:00:00Z]
          },
          attrs
        )
      )
    end

    test "videos outside the length limits are skipped, not waiting", %{conn: conn} do
      source = source_fixture(min_duration_seconds: 120)
      undownloaded(source, %{title: "Short clip", duration_seconds: 30})
      undownloaded(source, %{title: "Full match", duration_seconds: 900})

      {:ok, view, html} = open(conn, source)

      assert html =~ "Full match"
      refute html =~ "Short clip"
      assert html =~ "Waiting"

      html = view |> element("#toggle-excluded") |> render_click()
      assert html =~ "Short clip"
      assert html =~ "Skipped · Length"
    end

    test "videos that don't match the title filter are skipped", %{conn: conn} do
      source = source_fixture(title_filter_regex: "(?i)full match")
      undownloaded(source, %{title: "Backstage chat", duration_seconds: 300})
      undownloaded(source, %{title: "FULL MATCH: Main event", duration_seconds: 900})

      {:ok, view, html} = open(conn, source)

      assert html =~ "FULL MATCH: Main event"
      refute html =~ "Backstage chat"

      assert view |> element("#toggle-excluded") |> render_click() =~ "Skipped · Title"
    end
  end

  describe "turning a year off and on" do
    test "leaves videos alone that are blocked for another reason", %{conn: conn} do
      source = source_fixture()

      item =
        &media_item_fixture(
          Map.merge(%{source_id: source.id, media_filepath: nil, uploaded_at: ~U[2025-05-01 00:00:00Z]}, &1)
        )

      waiting = item.(%{})
      removed = item.(%{prevent_download: true, download_prevented_reason: "retention"})
      failed = item.(%{prevent_download: true, download_prevented_reason: "permanent_error", error_type: "permanent"})

      {:ok, view, html} = live_isolated(conn, YearGroupLive, session: %{"source_id" => source.id})
      assert html =~ "Downloading this year"

      toggle = fn -> view |> element("[phx-click=toggle_year]") |> render_click() end

      assert toggle.() =~ "Not downloading this year"
      assert Repo.reload!(waiting).download_prevented_reason == "manual"

      assert toggle.() =~ "Downloading this year"
      refute Repo.reload!(waiting).prevent_download

      assert %{prevent_download: true, download_prevented_reason: "retention"} = Repo.reload!(removed)
      assert %{prevent_download: true, download_prevented_reason: "permanent_error"} = Repo.reload!(failed)
    end
  end
end
