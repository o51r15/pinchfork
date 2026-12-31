defmodule PinchflatWeb.Sources.SourceEditLiveTest do
  use PinchflatWeb.ConnCase

  import Phoenix.LiveViewTest
  import Pinchflat.MediaFixtures
  import Pinchflat.SourcesFixtures
  import Pinchflat.ProfilesFixtures

  alias Pinchflat.Repo
  alias Pinchflat.Settings

  setup do
    Settings.set(onboarding: false)
    %{source: source_fixture(custom_name: "Woodworking Weekly")}
  end

  describe "the page" do
    test "has everything on it, and a menu to get there", %{conn: conn, source: source} do
      {:ok, view, html} = live(conn, ~p"/sources/#{source}/edit")

      assert html =~ "Edit source"
      assert has_element?(view, ~s(#source_custom_name[value="Woodworking Weekly"]))
      refute has_element?(view, "#source-form-save-bar")

      for "#" <> id <- Regex.scan(~r/href="(#[a-z-]+-card)"/, html, capture: :all_but_first) |> List.flatten() do
        assert has_element?(view, "section##{id}")
      end
    end
  end

  describe "the type" do
    @uc_id "UCHnyfMqiRRG1u-2MsSQLbXA"

    setup do
      stub(YtDlpRunnerMock, :run, fn _, :get_source_details, _, _, _ ->
        Jason.encode(%{
          playlist_id: @uc_id,
          playlist_title: "Woodworking Weekly - Videos",
          playlist_channel: "Woodworking Weekly",
          playlist_channel_id: @uc_id
        })
      end)

      source =
        source_fixture(
          custom_name: "My woodworking",
          original_url: "https://www.youtube.com/@woodworkingweekly",
          collection_type: :playlist,
          collection_id: @uc_id,
          collection_name: "Woodworking Weekly - Videos"
        )

      %{source: source}
    end

    test "can be corrected, and the name you gave stays", %{conn: conn, source: source} do
      {:ok, view, _html} = live(conn, ~p"/sources/#{source}/edit")
      assert has_element?(view, "#source_collection_type option[value=playlist][selected]")

      html = view |> form("#source-form", source: %{collection_type: "channel"}) |> render_submit()
      assert html =~ "Source saved."

      source = Repo.reload!(source)
      assert source.collection_type == :channel
      assert source.collection_id == @uc_id
      assert source.collection_name == "Woodworking Weekly"
      assert source.custom_name == "My woodworking"
    end

    test "is worked out again for a new link", %{conn: conn, source: source} do
      {:ok, view, _html} = live(conn, ~p"/sources/#{source}/edit")

      view |> form("#source-form", source: %{original_url: "@someoneelse"}) |> render_submit()
      assert Repo.reload!(source).collection_type == :channel
    end

    test "saving something else doesn't look anything up", %{conn: conn, source: source} do
      stub(YtDlpRunnerMock, :run, fn _, _, _, _, _ -> flunk("looked it up") end)
      {:ok, view, _html} = live(conn, ~p"/sources/#{source}/edit")

      assert view |> form("#source-form", source: %{custom_name: "Wood"}) |> render_submit() =~ "Source saved."
      assert Repo.reload!(source).collection_type == :playlist
    end

    test "isn't offered for a link to a playlist", %{conn: conn} do
      source = source_fixture(original_url: "https://www.youtube.com/playlist?list=PL123", collection_type: :playlist)
      {:ok, view, _html} = live(conn, ~p"/sources/#{source}/edit")

      refute has_element?(view, "#source_collection_type")
    end
  end

  describe "save model" do
    test "a change brings up the save bar and saving keeps you on the page", %{conn: conn, source: source} do
      {:ok, view, _html} = live(conn, ~p"/sources/#{source}/edit")

      view |> form("#source-form", source: %{custom_name: "Woodworking"}) |> render_change()
      assert has_element?(view, "#source-form-save-bar")

      html = view |> form("#source-form", source: %{custom_name: "Woodworking"}) |> render_submit()

      assert html =~ "Source saved."
      assert Repo.reload!(source).custom_name == "Woodworking"
      refute has_element?(view, "#source-form-save-bar")
    end

    test "discard puts the saved values back", %{conn: conn, source: source} do
      {:ok, view, _html} = live(conn, ~p"/sources/#{source}/edit")

      view |> form("#source-form", source: %{custom_name: "Something else"}) |> render_change()
      view |> element("#source-form-save-bar button", "Discard") |> render_click()

      assert has_element?(view, ~s(#source_custom_name[value="Woodworking Weekly"]))
      refute has_element?(view, "#source-form-save-bar")
    end

    test "saving leaves other fields alone", %{conn: conn} do
      source = source_fixture(title_filter_regex: "tutorial", min_duration_seconds: 90)
      {:ok, view, _html} = live(conn, ~p"/sources/#{source}/edit")

      view |> form("#source-form", source: %{custom_name: "Renamed"}) |> render_submit()

      source = Repo.reload!(source)
      assert source.custom_name == "Renamed"
      assert source.title_filter_regex == "tutorial"
      assert source.min_duration_seconds == 90
    end
  end

  describe "fields" do
    test "durations are typed as minutes and seconds", %{conn: conn, source: source} do
      {:ok, view, _html} = live(conn, ~p"/sources/#{source}/edit")

      view |> form("#source-form", source: %{min_duration: "1:30", max_duration: "1:02:00"}) |> render_submit()

      source = Repo.reload!(source)
      assert source.min_duration_seconds == 90
      assert source.max_duration_seconds == 3720
    end

    test "shows saved durations as minutes and seconds", %{conn: conn} do
      source = source_fixture(min_duration_seconds: 125)
      {:ok, view, _html} = live(conn, ~p"/sources/#{source}/edit")

      assert has_element?(view, ~s(#source_min_duration[value="2:05"]))
    end

    test "explains a duration it can't read", %{conn: conn, source: source} do
      {:ok, view, _html} = live(conn, ~p"/sources/#{source}/edit")

      html = view |> form("#source-form", source: %{min_duration: "a while"}) |> render_submit()

      assert html =~ "Use minutes and seconds"
      assert Repo.reload!(source).min_duration_seconds == nil
    end

    test "counts which indexed videos the title filter matches", %{conn: conn, source: source} do
      media_item_fixture(source_id: source.id, title: "Dovetail tutorial")
      media_item_fixture(source_id: source.id, title: "Shop tour")
      {:ok, view, _html} = live(conn, ~p"/sources/#{source}/edit")

      view |> form("#source-form", source: %{title_filter_regex: "tutorial"}) |> render_change()

      assert view |> element("#regex-matches") |> render() =~ ~r/Matches.*1.*of 2 videos/s
    end

    test "Any date clears the cutoff date", %{conn: conn} do
      source = source_fixture(download_cutoff_date: ~D[2024-01-01])
      {:ok, view, _html} = live(conn, ~p"/sources/#{source}/edit")

      view |> form("#source-form", source: %{cutoff_mode: "all"}) |> render_submit()

      assert Repo.reload!(source).download_cutoff_date == nil
    end

    test "Last 30 days sets the cutoff date", %{conn: conn, source: source} do
      {:ok, view, _html} = live(conn, ~p"/sources/#{source}/edit")

      view |> form("#source-form", source: %{cutoff_mode: "date"}) |> render_change()
      view |> element("button", "Last 30 days") |> render_click()
      view |> form("#source-form") |> render_submit()

      assert Repo.reload!(source).download_cutoff_date == Date.add(Date.utc_today(), -30)
    end

    test "turning on Fast Indexing makes the full scan monthly", %{conn: conn, source: source} do
      {:ok, view, _html} = live(conn, ~p"/sources/#{source}/edit")

      html = view |> form("#source-form", source: %{fast_index: "true"}) |> render_change()
      assert html =~ "once a month is enough"

      view |> form("#source-form", source: %{fast_index: "true"}) |> render_submit()
      assert Repo.reload!(source).index_frequency_minutes == 60 * 24 * 30
    end

    test "blocks a cookie-less client on a source that uses cookies", %{conn: conn} do
      source = source_fixture(cookie_behaviour: :when_needed)
      {:ok, view, _html} = live(conn, ~p"/sources/#{source}/edit")

      html = view |> form("#source-form", source: %{client_override: "android_vr"}) |> render_change()

      assert html =~ "doesn&#39;t support cookies"
    end

    test "can switch profile", %{conn: conn, source: source} do
      other = media_profile_fixture(name: "Archive")
      {:ok, view, _html} = live(conn, ~p"/sources/#{source}/edit")

      view |> form("#source-form", source: %{media_profile_id: other.id}) |> render_submit()

      assert Repo.reload!(source).media_profile_id == other.id
    end
  end

  describe "the note about the API key" do
    test "links to where a key is added when there is none", %{conn: conn} do
      Pinchflat.Settings.set(youtube_api_key: nil)
      {:ok, view, _html} = live(conn, ~p"/sources/#{Pinchflat.SourcesFixtures.source_fixture()}/edit")
      assert has_element?(view, "#api-key-note a[href='/settings/youtube']", "Add a key")
      assert has_element?(view, "#api-key-note", "You don't need an API key")
    end

    test "says the key is used when there is one", %{conn: conn} do
      Pinchflat.Settings.set(youtube_api_key: "abc")
      {:ok, view, _html} = live(conn, ~p"/sources/#{Pinchflat.SourcesFixtures.source_fixture()}/edit")
      assert has_element?(view, "#api-key-note", "Uses your YouTube API key")
      refute has_element?(view, "#api-key-note a")
    end
  end

  test "switching Fast Indexing off goes back to a daily check", %{conn: conn} do
    source = Pinchflat.SourcesFixtures.source_fixture(fast_index: true, index_frequency_minutes: 43_200)
    {:ok, view, _html} = live(conn, ~p"/sources/#{source}/edit")

    view |> form("#source-form", source: %{fast_index: "false"}) |> render_change()
    assert has_element?(view, "#source_index_frequency_minutes option[selected][value='1440']")

    # Changed their mind: back to how it was
    view |> form("#source-form", source: %{fast_index: "true"}) |> render_change()
    refute has_element?(view, "#source-form-save-bar")

    view |> form("#source-form", source: %{fast_index: "false"}) |> render_change()
    view |> form("#source-form") |> render_submit()
    assert Repo.reload!(source).index_frequency_minutes == 1440
  end
end
