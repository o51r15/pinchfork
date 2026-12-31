defmodule PinchflatWeb.MediaProfileControllerTest do
  use PinchflatWeb.ConnCase

  import Pinchflat.SourcesFixtures
  import Pinchflat.ProfilesFixtures

  alias Pinchflat.Repo
  alias Pinchflat.Settings
  alias Pinchflat.Profiles.MediaProfileDeletionWorker

  setup do
    Settings.set(onboarding: false)

    :ok
  end

  describe "index" do
    test "lists all media_profiles", %{conn: conn} do
      profile = media_profile_fixture()
      conn = get(conn, ~p"/media_profiles")

      assert html_response(conn, 200) =~ "Media Profiles"
      assert html_response(conn, 200) =~ profile.name
    end

    test "omits profiles that have marked_for_deletion_at set", %{conn: conn} do
      profile = media_profile_fixture(marked_for_deletion_at: DateTime.utc_now())
      conn = get(conn, ~p"/media_profiles")
      refute html_response(conn, 200) =~ profile.name
    end

    test "says when a profile uses a custom format", %{conn: conn} do
      profile = media_profile_fixture(format_selector: "worst", format_selector_enabled: true)
      assert conn |> get(~p"/media_profiles") |> html_response(200) =~ "Custom format"

      Repo.update!(Ecto.Changeset.change(profile, format_selector_enabled: false))
      refute conn |> get(~p"/media_profiles") |> html_response(200) =~ "Custom format"
    end
  end

  describe "delete media_profile in all cases" do
    setup [:create_media_profile]

    test "redirects to the media_profiles page", %{conn: conn, media_profile: media_profile} do
      conn = delete(conn, ~p"/media_profiles/#{media_profile}")

      assert redirected_to(conn) == ~p"/media_profiles"
    end

    test "sets marked_for_deletion_at", %{conn: conn, media_profile: media_profile} do
      delete(conn, ~p"/media_profiles/#{media_profile}")
      assert Repo.reload!(media_profile).marked_for_deletion_at
    end
  end

  describe "delete media_profile when just deleting the records" do
    setup [:create_media_profile]

    test "enqueues a job without the delete_files arg", %{conn: conn, media_profile: media_profile} do
      delete(conn, ~p"/media_profiles/#{media_profile}")

      assert [%{args: %{"delete_files" => false}}] = all_enqueued(worker: MediaProfileDeletionWorker)
    end
  end

  describe "delete media_profile when deleting the records and files" do
    setup [:create_media_profile]

    setup do
      stub(UserScriptRunnerMock, :run, fn _event_type, _data -> {:ok, "", 0} end)

      :ok
    end

    test "enqueues a job with the delete_files arg", %{conn: conn, media_profile: media_profile} do
      delete(conn, ~p"/media_profiles/#{media_profile}?delete_files=true")

      assert [%{args: %{"delete_files" => true}}] = all_enqueued(worker: MediaProfileDeletionWorker)
    end
  end

  describe "delete media_profile when sources use it" do
    setup [:create_media_profile]

    setup %{media_profile: media_profile} do
      source = source_fixture(media_profile_id: media_profile.id, custom_name: "Woodworking Weekly")

      %{source: source}
    end

    test "does not delete the profile", %{conn: conn, media_profile: media_profile} do
      conn = delete(conn, ~p"/media_profiles/#{media_profile}")

      assert redirected_to(conn) == ~p"/media_profiles/#{media_profile}"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "used by 1 source"
      refute Repo.reload!(media_profile).marked_for_deletion_at
      assert [] = all_enqueued(worker: MediaProfileDeletionWorker)
    end

    test "allows deletion once the only source is being deleted", %{conn: conn, media_profile: media_profile} do
      Repo.update_all(Pinchflat.Sources.Source, set: [marked_for_deletion_at: DateTime.utc_now()])

      conn = delete(conn, ~p"/media_profiles/#{media_profile}")

      assert redirected_to(conn) == ~p"/media_profiles"
      assert Repo.reload!(media_profile).marked_for_deletion_at
    end

    test "the show page lists the sources with edit and delete links", %{
      conn: conn,
      media_profile: media_profile,
      source: source
    } do
      html = conn |> get(~p"/media_profiles/#{media_profile}") |> html_response(200)

      assert html =~ "Used by 1 source"
      assert html =~ "Woodworking Weekly"
      assert html =~ ~s(href="/sources/#{source.id}/edit")
      assert html =~ "return_to=/media_profiles/#{media_profile.id}"
      assert html =~ "This profile is in use"
      refute html =~ "Nothing uses this profile"
    end

    test "the show page offers deletion when nothing uses the profile", %{conn: conn} do
      unused = media_profile_fixture()
      html = conn |> get(~p"/media_profiles/#{unused}") |> html_response(200)

      assert html =~ "No sources use this profile"
      assert html =~ "Nothing uses this profile"
    end
  end

  defp create_media_profile(_) do
    media_profile = media_profile_fixture()

    %{media_profile: media_profile}
  end
end
