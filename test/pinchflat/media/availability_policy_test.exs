defmodule Pinchflat.Media.AvailabilityPolicyTest do
  use Pinchflat.DataCase

  import Pinchflat.MediaFixtures
  import Pinchflat.SourcesFixtures

  alias Pinchflat.Media
  alias Pinchflat.Sources
  alias Pinchflat.Media.AvailabilityPolicy
  alias Pinchflat.Downloading.MediaDownloadWorker

  setup do
    stub(UserScriptRunnerMock, :run, fn _, _ -> {:ok, "", 0} end)

    :ok
  end

  # What a scan does when it comes across a video it already knows
  defp rescan(source, item, availability \\ "public") do
    attrs = %Pinchflat.YtDlp.Media{
      media_id: item.media_id,
      title: item.title,
      description: "",
      original_url: item.original_url,
      livestream: false,
      short_form_content: false,
      uploaded_at: item.uploaded_at,
      duration_seconds: 100,
      predicted_media_filepath: "/x",
      playlist_index: 0,
      availability: availability
    }

    {:ok, _} =
      Media.create_media_item_from_backend_attrs(source, attrs, AvailabilityPolicy.attrs(availability, source))

    Repo.reload!(item)
  end

  describe "for_availability/2" do
    test "public and unlisted videos follow the public switch" do
      for availability <- [nil, "public", "unlisted"] do
        assert {false, nil} = AvailabilityPolicy.for_availability(availability, source_fixture())

        assert {true, "policy_public"} =
                 AvailabilityPolicy.for_availability(availability, source_fixture(%{download_public_videos: false}))
      end
    end

    test "members-only videos follow the members switch" do
      for availability <- ["subscriber_only", "premium_only", "needs_auth"] do
        assert {true, "policy_members"} =
                 AvailabilityPolicy.for_availability(availability, source_fixture(%{download_members_videos: false}))

        assert {false, nil} =
                 AvailabilityPolicy.for_availability(availability, source_fixture(%{download_members_videos: true}))
      end
    end

    test "private and unknown videos are always blocked" do
      assert {true, "policy_other"} = AvailabilityPolicy.for_availability("private", source_fixture())
    end
  end

  describe "a video that was removed on purpose" do
    test "stays removed after the retention period and a rescan" do
      source = source_fixture(%{retention_period_days: 7})

      item =
        media_item_with_attachments(%{
          source_id: source.id,
          media_downloaded_at: DateTime.add(DateTime.utc_now(), -10, :day)
        })

      :ok = perform_job(Pinchflat.Downloading.MediaRetentionWorker, %{})
      item = rescan(source, item)

      assert item.media_filepath == nil
      assert item.download_prevented_reason == "retention"
      refute Media.pending_download?(item)
    end

    test "comes back when it's turned on again by hand" do
      source = source_fixture()

      item =
        media_item_fixture(%{
          source_id: source.id,
          media_filepath: nil,
          prevent_download: true,
          download_prevented_reason: "retention"
        })

      {:ok, item} = Media.update_media_item(item, %{prevent_download: false, download_prevented_reason: nil})
      item = rescan(source, item)

      assert Media.pending_download?(item)
    end
  end

  describe "changing a source's switches" do
    test "turning public videos off stops the ones that aren't downloaded and keeps the rest" do
      source = source_fixture(%{download_members_videos: true})
      waiting = media_item_fixture(%{source_id: source.id, media_filepath: nil, availability: "public"})
      members = media_item_fixture(%{source_id: source.id, media_filepath: nil, availability: "subscriber_only"})
      on_disk = media_item_fixture(%{source_id: source.id, availability: "public"})
      {:ok, _} = MediaDownloadWorker.kickoff_with_task(waiting)

      {:ok, _} = Sources.update_source(source, %{download_public_videos: false})

      waiting = Repo.reload!(waiting)
      assert waiting.download_prevented_reason == "policy_public"
      refute Media.pending_download?(waiting)
      assert Repo.reload!(members) |> Media.pending_download?()

      on_disk_after = Repo.reload!(on_disk)
      assert on_disk_after.media_filepath == on_disk.media_filepath
      refute on_disk_after.prevent_download

      assert [%{args: %{"id" => id}}] = all_enqueued(worker: MediaDownloadWorker)
      assert id == members.id
    end

    test "turning members-only videos on downloads the ones already found" do
      source = source_fixture(%{download_members_videos: false})

      members =
        media_item_fixture(%{
          source_id: source.id,
          media_filepath: nil,
          availability: "subscriber_only",
          prevent_download: true,
          download_prevented_reason: "policy_members"
        })

      {:ok, _} = Sources.update_source(source, %{download_members_videos: true})

      assert Repo.reload!(members) |> Media.pending_download?()
      assert_enqueued(worker: MediaDownloadWorker, args: %{"id" => members.id})
    end

    test "leaves videos alone that are off for another reason" do
      source = source_fixture(%{download_public_videos: false})

      items =
        for reason <- ~w(manual user_script permanent_error retention policy_other) do
          media_item_fixture(%{
            source_id: source.id,
            media_filepath: nil,
            prevent_download: true,
            download_prevented_reason: reason
          })
        end

      {:ok, _} = Sources.update_source(source, %{download_public_videos: true})

      for item <- items do
        after_change = Repo.reload!(item)
        assert after_change.prevent_download
        assert after_change.download_prevented_reason == item.download_prevented_reason
      end
    end
  end
end
