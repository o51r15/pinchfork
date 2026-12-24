defmodule Pinchflat.Media.FileSyncingWorkerTest do
  use Pinchflat.DataCase

  import Pinchflat.MediaFixtures
  import Pinchflat.SourcesFixtures

  alias Pinchflat.Media.FileSyncingWorker

  describe "kickoff_with_task/3" do
    test "starts the worker" do
      source = source_fixture()

      assert [] = all_enqueued(worker: FileSyncingWorker)
      assert {:ok, _} = FileSyncingWorker.kickoff_with_task(source)
      assert [_] = all_enqueued(worker: FileSyncingWorker)
    end

    test "attaches a task" do
      source = source_fixture()

      assert {:ok, task} = FileSyncingWorker.kickoff_with_task(source)
      assert task.source_id == source.id
    end
  end

  describe "perform/1" do
    test "syncs file presence on disk" do
      source = source_fixture()
      # An empty downloads folder would look like a drive that isn't there
      media_item_with_attachments(%{source_id: source.id})
      media_item = media_item_fixture(%{media_filepath: "/tmp/missing.mp4", source_id: source.id})

      perform_job(FileSyncingWorker, %{"id" => source.id})
      updated_media_item = Repo.reload!(media_item)

      refute updated_media_item.media_filepath
    end

    test "changes nothing when the downloads folder is gone" do
      source = source_fixture()
      media_item = media_item_with_attachments(%{source_id: source.id})
      media_directory = Application.get_env(:pinchflat, :media_directory)
      on_exit(fn -> Application.put_env(:pinchflat, :media_directory, media_directory) end)
      Application.put_env(:pinchflat, :media_directory, "/not/mounted")

      assert {:cancel, _} = perform_job(FileSyncingWorker, %{"id" => source.id, "confirmed" => true})
      assert Repo.reload!(media_item).media_filepath
    end

    test "changes nothing when most files are missing, until that's confirmed" do
      source = source_fixture()
      items = for n <- 1..4, do: media_item_fixture(%{media_filepath: "/tmp/gone_#{n}.mp4", source_id: source.id})
      kept = media_item_with_attachments(%{source_id: source.id})

      assert {:cancel, message} = perform_job(FileSyncingWorker, %{"id" => source.id})
      assert message =~ "4 of 5"
      assert Enum.all?(items, &Repo.reload!(&1).media_filepath)

      assert :ok = perform_job(FileSyncingWorker, %{"id" => source.id, "confirmed" => true})
      refute Enum.any?(items, &Repo.reload!(&1).media_filepath)
      assert Repo.reload!(kept).media_filepath
    end
  end
end
