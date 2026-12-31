defmodule PinchflatWeb.Sources.SourceNewLiveTest do
  use PinchflatWeb.ConnCase

  import Phoenix.LiveViewTest
  import Pinchflat.SourcesFixtures
  import Pinchflat.ProfilesFixtures

  alias Pinchflat.Repo
  alias Pinchflat.Settings
  alias Pinchflat.Sources.Source

  @channel_url "https://www.youtube.com/@woodworkingweekly"

  setup do
    Settings.set(onboarding: false)
    %{profile: media_profile_fixture(name: "TV Shows")}
  end

  describe "the form" do
    test "renders with the first profile chosen", %{conn: conn, profile: profile} do
      {:ok, view, html} = live(conn, ~p"/sources/new")

      assert html =~ "Add source"
      assert has_element?(view, ~s(#source_media_profile_id option[value="#{profile.id}"][selected]))
    end

    test "asks for a profile first when there are none", %{conn: conn, profile: profile} do
      Repo.delete!(profile)
      {:ok, _view, html} = live(conn, ~p"/sources/new")

      assert html =~ "You need a media profile first"
    end
  end

  describe "looking up the link" do
    test "fills in the name from YouTube", %{conn: conn} do
      expect(YtDlpRunnerMock, :run, fn @channel_url, :get_source_details, _, _, _ -> channel_json() end)
      {:ok, view, _html} = live(conn, ~p"/sources/new")

      view |> form("#source-form", source: %{url: @channel_url}) |> render_change()
      html = render_async(view)

      assert html =~ "Woodworking Weekly"
      assert html =~ "Channel"
      assert has_element?(view, ~s(#source_custom_name[value="Woodworking Weekly"]))
    end

    test "keeps a name the user typed", %{conn: conn} do
      expect(YtDlpRunnerMock, :run, fn _, :get_source_details, _, _, _ -> channel_json() end)
      {:ok, view, _html} = live(conn, ~p"/sources/new")

      view |> form("#source-form", source: %{custom_name: "My woodworking"}) |> render_change()
      view |> form("#source-form", source: %{url: @channel_url}) |> render_change()
      render_async(view)

      assert has_element?(view, ~s(#source_custom_name[value="My woodworking"]))
    end

    test "offers a single video's channel, and the playlist it's in", %{conn: conn} do
      expect(YtDlpRunnerMock, :run, fn "https://www.youtube.com/watch?v=abc", :get_source_details, _, _, _ ->
        channel_json()
      end)

      expect(YtDlpRunnerMock, :run, fn "https://www.youtube.com/channel/UCwood", :get_source_details, _, _, _ ->
        channel_json()
      end)

      {:ok, view, _html} = live(conn, ~p"/sources/new")

      view |> form("#source-form", source: %{url: "https://youtube.com/watch?v=abc&list=PL1"}) |> render_change()
      assert render_async(view) =~ "a single video"
      assert has_element?(view, "button", "The playlist it")
      assert view |> form("#source-form") |> render_submit() =~ "Pick its channel or playlist below"

      view |> element("button", "The channel: Woodworking Weekly") |> render_click()
      render_async(view)
      view |> form("#source-form") |> render_submit()

      assert Repo.one!(Source).original_url == "https://www.youtube.com/channel/UCwood"
    end

    test "understands an @name", %{conn: conn} do
      expect(YtDlpRunnerMock, :run, fn @channel_url, :get_source_details, _, _, _ -> channel_json() end)
      {:ok, view, _html} = live(conn, ~p"/sources/new")

      view |> form("#source-form", source: %{url: "@woodworkingweekly"}) |> render_change()
      assert render_async(view) =~ "Woodworking Weekly"

      view |> form("#source-form") |> render_submit()
      assert Repo.one!(Source).original_url == @channel_url
    end

    test "says what a whole channel would take", %{conn: conn} do
      expect(YtDlpRunnerMock, :run, fn _, :get_source_details, _, _, _ -> channel_json() end)

      expect(YtDlpRunnerMock, :run, fn "https://www.youtube.com/@woodworkingweekly/videos", :count_media, _, _, _ ->
        {:ok, Enum.map_join(1..400, "\n", &~s({"id": "v#{&1}", "duration": 600}))}
      end)

      {:ok, view, _html} = live(conn, ~p"/sources/new")
      view |> form("#source-form", source: %{url: @channel_url}) |> render_change()
      render_async(view)

      assert render_async(view) =~ "400 videos"
      refute has_element?(view, "#big-channel-warning")

      view |> form("#source-form", source: %{mode: "all"}) |> render_change()
      assert view |> element("#big-channel-warning") |> render() =~ "400 videos, roughly"
    end

    test "starts a channel with the last 30 days and a playlist with everything", %{conn: conn} do
      stub(YtDlpRunnerMock, :run, fn
        "https://www.youtube.com/playlist" <> _, :get_source_details, _, _, _ ->
          {:ok,
           Phoenix.json_library().encode!(%{channel: "A", channel_id: "UCa", playlist_id: "PL1", playlist_title: "Mix"})}

        _, :get_source_details, _, _, _ ->
          channel_json()

        _, :count_media, _, _, _ ->
          {:error, "no", 1}
      end)

      {:ok, view, _html} = live(conn, ~p"/sources/new")
      assert has_element?(view, "input[value=recent][checked]")

      view
      |> form("#source-form", source: %{url: "https://www.youtube.com/playlist?list=PL1"})
      |> render_change()

      render_async(view)
      assert has_element?(view, "input[value=all][checked]")

      view |> form("#source-form", source: %{url: @channel_url}) |> render_change()
      render_async(view)
      view |> form("#source-form") |> render_submit()

      assert Repo.one!(Source).download_cutoff_date == Date.add(Date.utc_today(), -30)
    end

    test "says so when the link can't be found", %{conn: conn} do
      expect(YtDlpRunnerMock, :run, fn _, :get_source_details, _, _, _ ->
        {:error, "ERROR: This channel does not exist", 1}
      end)

      {:ok, view, _html} = live(conn, ~p"/sources/new")
      view |> form("#source-form", source: %{url: "https://www.youtube.com/@nobody"}) |> render_change()

      html = render_async(view)
      assert html =~ "nothing at that address"
      assert html =~ "This channel does not exist"
    end

    test "looks up a link passed in from Discovery", %{conn: conn} do
      expect(YtDlpRunnerMock, :run, fn @channel_url, :get_source_details, _, _, _ -> channel_json() end)

      {:ok, view, _html} = live(conn, ~p"/sources/new?prefill_url=#{@channel_url}")

      assert render_async(view) =~ "Woodworking Weekly"
    end
  end

  describe "adding" do
    test "adds the source with one lookup and opens it", %{conn: conn, profile: profile} do
      # Exactly one yt-dlp call: the preview's result is reused when saving
      expect(YtDlpRunnerMock, :run, 1, fn _, :get_source_details, _, _, _ -> channel_json() end)
      {:ok, view, _html} = live(conn, ~p"/sources/new")

      view |> form("#source-form", source: %{url: @channel_url}) |> render_change()
      render_async(view)

      view |> form("#source-form", source: %{mode: "all", fast_index: "true"}) |> render_submit()
      {path, _flash} = assert_redirect(view)

      source = Repo.one!(Source)
      assert path == "/sources/#{source.id}"
      assert source.custom_name == "Woodworking Weekly"
      assert source.collection_type == :channel
      assert source.media_profile_id == profile.id
      assert source.download_media
      assert source.fast_index
      assert source.index_frequency_minutes == 60 * 24 * 30
    end

    test "New videos only starts from today", %{conn: conn} do
      stub(YtDlpRunnerMock, :run, fn _, :get_source_details, _, _, _ -> channel_json() end)
      {:ok, view, _html} = live(conn, ~p"/sources/new")

      view |> form("#source-form", source: %{url: @channel_url, mode: "new"}) |> render_submit()

      assert Repo.one!(Source).download_cutoff_date == Date.utc_today()
    end

    test "From a date needs a date, then uses it", %{conn: conn} do
      stub(YtDlpRunnerMock, :run, fn _, :get_source_details, _, _, _ -> channel_json() end)
      {:ok, view, _html} = live(conn, ~p"/sources/new")

      view |> form("#source-form", source: %{url: @channel_url, mode: "date"}) |> render_change()
      html = view |> form("#source-form", source: %{cutoff_date: ""}) |> render_submit()
      assert html =~ "Pick a date."

      view |> element("button", "Last year") |> render_click()
      view |> form("#source-form") |> render_submit()

      assert Repo.one!(Source).download_cutoff_date == Date.add(Date.utc_today(), -365)
    end

    test "Nothing yet indexes without downloading", %{conn: conn} do
      stub(YtDlpRunnerMock, :run, fn _, :get_source_details, _, _, _ -> channel_json() end)
      {:ok, view, _html} = live(conn, ~p"/sources/new")

      view |> form("#source-form", source: %{url: @channel_url, mode: "none"}) |> render_submit()

      refute Repo.one!(Source).download_media
    end

    test "explains a duplicate", %{conn: conn, profile: profile} do
      stub(YtDlpRunnerMock, :run, fn _, :get_source_details, _, _, _ -> channel_json() end)
      source_fixture(collection_id: "UCwood", media_profile_id: profile.id)
      {:ok, view, _html} = live(conn, ~p"/sources/new")

      html = view |> form("#source-form", source: %{url: @channel_url}) |> render_submit()

      assert html =~ "You already have this channel"
    end

    test "needs a link", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/sources/new")

      assert view |> form("#source-form") |> render_submit() =~ "Paste a channel or playlist link."
    end

    test "copies settings from a template source", %{conn: conn} do
      stub(YtDlpRunnerMock, :run, fn _, :get_source_details, _, _, _ -> channel_json() end)

      template =
        source_fixture(
          custom_name: "Template source",
          title_filter_regex: "woodworking",
          cookie_behaviour: :when_needed,
          download_media: false
        )

      {:ok, view, html} = live(conn, ~p"/sources/new?template_id=#{template.id}")
      assert html =~ "Settings are copied from"

      view |> form("#source-form", source: %{url: @channel_url}) |> render_submit()

      source = Repo.get_by!(Source, collection_id: "UCwood")
      assert source.title_filter_regex == "woodworking"
      assert source.cookie_behaviour == :when_needed
      refute source.download_media
    end
  end

  defp channel_json do
    {:ok,
     Phoenix.json_library().encode!(%{
       channel: "Woodworking Weekly",
       channel_id: "UCwood",
       playlist_id: "UCwood",
       playlist_title: "Woodworking Weekly - Videos"
     })}
  end

  describe "the note about the API key" do
    test "links to where a key is added when there is none", %{conn: conn} do
      Pinchflat.Settings.set(youtube_api_key: nil)
      {:ok, view, _html} = live(conn, ~p"/sources/new")
      assert has_element?(view, "#api-key-note a[href='/settings/youtube']", "Add a key")
      assert has_element?(view, "#api-key-note", "You don't need an API key")
    end

    test "says the key is used when there is one", %{conn: conn} do
      Pinchflat.Settings.set(youtube_api_key: "abc")
      {:ok, view, _html} = live(conn, ~p"/sources/new")
      assert has_element?(view, "#api-key-note", "Uses your YouTube API key")
      refute has_element?(view, "#api-key-note a")
    end
  end

  describe "the schedule" do
    test "is there while Fast Indexing is off, and saved", %{conn: conn} do
      stub(YtDlpRunnerMock, :run, fn _, _, _, _, _ -> channel_json() end)
      {:ok, view, _html} = live(conn, ~p"/sources/new")
      assert has_element?(view, "#check-schedule option[selected][value='1440']")

      view |> form("#source-form", source: %{fast_index: "true"}) |> render_change()
      refute has_element?(view, "#check-schedule")

      view |> form("#source-form", source: %{fast_index: "false"}) |> render_change()
      view |> form("#source-form", source: %{url: @channel_url, index_frequency_minutes: "10080"}) |> render_submit()

      assert Repo.one!(Source).index_frequency_minutes == 10_080
    end
  end

  describe "channel or playlist" do
    @uc_id "UCHnyfMqiRRG1u-2MsSQLbXA"

    # What yt-dlp says when YouTube holds back the first video's details
    defp blocked_json do
      Jason.encode(%{
        playlist_id: @uc_id,
        playlist_title: "Woodworking Weekly - Videos",
        playlist_channel: "Woodworking Weekly",
        playlist_channel_id: @uc_id
      })
    end

    setup do
      stub(YtDlpRunnerMock, :run, fn
        _, :get_source_details, _, _, _ -> blocked_json()
        _, _, _, _, _ -> {:ok, ""}
      end)

      :ok
    end

    test "a channel is a channel when its first video's details are missing", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/sources/new")

      view |> form("#source-form", source: %{url: "@woodworkingweekly"}) |> render_change()
      render_async(view)

      assert has_element?(view, "#lookup-preview", "Channel")
      assert has_element?(view, ~s(#source_custom_name[value="Woodworking Weekly"]))

      view |> form("#source-form") |> render_submit()
      assert %{collection_type: :channel, collection_id: @uc_id} = Repo.one!(Source)
    end

    test "the type can be picked by hand, and back", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/sources/new")

      view |> form("#source-form", source: %{url: @channel_url}) |> render_change()
      render_async(view)

      view |> element("#type-choice button", "Add it as a playlist") |> render_click()
      render_async(view)
      assert has_element?(view, ~s(#source_custom_name[value="Woodworking Weekly - Videos"]))

      view |> element("#type-choice button", "Add it as a channel") |> render_click()
      render_async(view)
      assert has_element?(view, ~s(#source_custom_name[value="Woodworking Weekly"]))

      view |> element("#type-choice button", "Add it as a playlist") |> render_click()
      view |> form("#source-form") |> render_submit()
      assert %{collection_type: :playlist, collection_id: @uc_id} = Repo.one!(Source)
    end

    test "what was picked is for that link only", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/sources/new")

      view |> form("#source-form", source: %{url: @channel_url}) |> render_change()
      render_async(view)
      view |> element("#type-choice button", "Add it as a playlist") |> render_click()

      view |> form("#source-form", source: %{url: "@someoneelse"}) |> render_change()
      render_async(view)
      view |> form("#source-form") |> render_submit()
      assert Repo.one!(Source).collection_type == :channel
    end

    test "there's no choice for a link to a playlist", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/sources/new")

      view |> form("#source-form", source: %{url: "https://www.youtube.com/playlist?list=PL123"}) |> render_change()
      render_async(view)

      assert has_element?(view, "#lookup-preview", "Playlist")
      refute has_element?(view, "#type-choice")
    end
  end

  describe "step by step" do
    setup do
      stub(YtDlpRunnerMock, :run, fn _, _, _, _, _ -> channel_json() end)
      :ok
    end

    defp visible_step(view) do
      Enum.find(~w(channel videos settings), &(not has_element?(view, "#step-#{&1}.hidden")))
    end

    test "goes through the steps and saves what was set on each", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/sources/new")
      assert visible_step(view) == "channel"

      view |> form("#source-form", source: %{url: @channel_url}) |> render_submit(%{"go" => "next"})
      assert visible_step(view) == "videos"

      view
      |> form("#source-form",
        source: %{min_duration: "1:30", title_filter_regex: "wood", download_members_videos: "false"}
      )
      |> render_submit(%{"go" => "next"})

      assert visible_step(view) == "settings"
      view |> element("#toggle-more") |> render_click()

      view
      |> form("#source-form", source: %{retention_period_days: "14", cookie_behaviour: "when_needed"})
      |> render_submit()

      source = Repo.one!(Source)
      assert source.min_duration_seconds == 90
      assert source.title_filter_regex == "wood"
      assert source.retention_period_days == 14
      assert source.cookie_behaviour == :when_needed
      refute source.download_members_videos
    end

    test "stays on a step that isn't in order", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/sources/new")

      assert view |> form("#source-form") |> render_submit(%{"go" => "next"}) =~ "Paste a channel"
      view |> element("#source-steps button", "Settings") |> render_click()
      assert visible_step(view) == "channel"

      view |> form("#source-form", source: %{url: @channel_url}) |> render_submit(%{"go" => "next"})
      view |> form("#source-form", source: %{max_duration: "long"}) |> render_submit(%{"go" => "next"})
      assert visible_step(view) == "videos"
      assert has_element?(view, "[role=alert]", "another look")
    end

    test "can be added right after the channel is found", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/sources/new")
      refute has_element?(view, "#add-source")

      view |> form("#source-form", source: %{url: @channel_url}) |> render_change()
      render_async(view)
      assert has_element?(view, "#add-source", "Add now")

      view |> form("#source-form") |> render_submit()
      assert Repo.one!(Source).download_cutoff_date == Date.add(Date.utc_today(), -30)
    end

    test "copies every option from another source", %{conn: conn} do
      template = source_fixture(min_duration_seconds: 125, title_filter_regex: "a", retention_period_days: 3)
      {:ok, view, _html} = live(conn, ~p"/sources/new?template_id=#{template.id}")

      assert has_element?(view, "#source_min_duration[value='2:05']")
      view |> form("#source-form", source: %{url: @channel_url, retention_period_days: ""}) |> render_submit()

      source = Repo.get_by!(Source, original_url: @channel_url)
      assert source.min_duration_seconds == 125
      assert source.title_filter_regex == "a"
      assert source.retention_period_days == nil
    end
  end
end
