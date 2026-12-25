defmodule Pinchflat.Media.FileSyncingTest do
  use Pinchflat.DataCase

  import Pinchflat.MediaFixtures

  alias Pinchflat.Media.FileSyncing
  alias Pinchflat.Downloading.StagingPaths

  describe "delete_outdated_files/2" do
    test "deletes outdated non-subtitle files" do
      new_media_item = media_item_with_attachments()
      old_media_item = media_item_with_attachments()

      assert :ok = FileSyncing.delete_outdated_files(old_media_item, new_media_item)

      assert File.exists?(new_media_item.media_filepath)
      refute File.exists?(old_media_item.media_filepath)
    end

    test "doesn't delete non-subtitle files if the new file is the same" do
      new_media_item = media_item_with_attachments()
      old_media_item = media_item_fixture(%{media_filepath: new_media_item.media_filepath})

      assert :ok = FileSyncing.delete_outdated_files(old_media_item, new_media_item)

      assert File.exists?(new_media_item.media_filepath)
      assert File.exists?(old_media_item.media_filepath)
    end

    test "doesn't delete the old file if the new file is missing that key" do
      new_media_item = media_item_fixture(%{media_filepath: nil})
      old_media_item = media_item_with_attachments()

      assert :ok = FileSyncing.delete_outdated_files(old_media_item, new_media_item)

      assert File.exists?(old_media_item.media_filepath)
    end

    test "deletes outdated subtitle files" do
      new_media_item = media_item_with_attachments()
      old_media_item = media_item_with_attachments()

      assert :ok = FileSyncing.delete_outdated_files(old_media_item, new_media_item)

      assert File.exists?(get_subtitle_filepath(new_media_item, "en"))
      refute File.exists?(get_subtitle_filepath(old_media_item, "en"))
    end

    test "keeps old subtitle files if the new file is the same" do
      new_media_item = media_item_with_attachments()
      old_media_item = media_item_fixture(%{subtitle_filepaths: new_media_item.subtitle_filepaths})

      assert :ok = FileSyncing.delete_outdated_files(old_media_item, new_media_item)

      assert File.exists?(get_subtitle_filepath(new_media_item, "en"))
      assert File.exists?(get_subtitle_filepath(old_media_item, "en"))
    end

    test "doesn't delete old subtitle files if the new file is missing that key" do
      new_media_item = media_item_fixture(%{subtitle_filepaths: []})
      old_media_item = media_item_with_attachments()

      assert :ok = FileSyncing.delete_outdated_files(old_media_item, new_media_item)

      assert File.exists?(get_subtitle_filepath(old_media_item, "en"))
    end
  end

  describe "repair_all/0" do
    test "corrects converted videos and missing sizes, and leaves missing files alone" do
      converted = media_item_with_attachments()
      new_name = Path.rootname(converted.media_filepath) <> ".mkv"
      File.rename!(converted.media_filepath, new_name)
      unsized = media_item_with_attachments(%{media_size_bytes: nil})
      gone = media_item_fixture(%{media_filepath: "/tmp/gone.mp4"})

      assert FileSyncing.repair_all() == 2
      assert Repo.reload!(converted).media_filepath == new_name
      assert Repo.reload!(unsized).media_size_bytes > 0
      assert Repo.reload!(gone).media_filepath == "/tmp/gone.mp4"

      assert FileSyncing.repair_all() == 0
    end

    test "corrects thumbnails and subtitles that were recorded in the staging directory, or not at all" do
      downloads = Application.get_env(:pinchflat, :media_directory)
      folder = "repair-#{System.unique_integer([:positive])}"
      on_exit(fn -> File.rm_rf!(Path.join(downloads, folder)) end)
      File.mkdir_p!(Path.join(downloads, folder))
      for name <- ~w(x.mp4 x-thumb.jpg x.en.srt), do: File.write!(Path.join([downloads, folder, name]), "hi")

      staged = &Path.join([StagingPaths.staging_base(), "some_id", folder, &1])

      media_item =
        media_item_fixture(%{
          media_filepath: Path.join([downloads, folder, "x.mp4"]),
          media_size_bytes: 2,
          thumbnail_filepath: nil,
          subtitle_filepaths: [["de", staged.("x.de.srt")], ["en", staged.("x.en.srt")]]
        })

      assert FileSyncing.repair_all() == 1

      media_item = Repo.reload!(media_item)
      assert media_item.thumbnail_filepath == Path.join([downloads, folder, "x-thumb.jpg"])
      assert media_item.subtitle_filepaths == [["en", Path.join([downloads, folder, "x.en.srt"])]]
      assert FileSyncing.repair_all() == 0
    end
  end

  describe "sync_file_presence_on_disk/1" do
    test "matches files up again when they come back" do
      media_item = media_item_with_attachments()
      filepaths = [media_item.media_filepath, media_item.thumbnail_filepath, get_subtitle_filepath(media_item, "en")]
      Enum.each(filepaths, &File.rename!(&1, &1 <> ".away"))

      assert [gone] = FileSyncing.sync_file_presence_on_disk([media_item])
      assert {nil, nil, []} = {gone.media_filepath, gone.thumbnail_filepath, gone.subtitle_filepaths}

      # Syncing again while they're still gone doesn't forget them
      assert [gone] = FileSyncing.sync_file_presence_on_disk([gone])

      Enum.each(filepaths, &File.rename!(&1 <> ".away", &1))

      assert [back] = FileSyncing.sync_file_presence_on_disk([gone])
      assert back.media_filepath == media_item.media_filepath
      assert back.thumbnail_filepath == media_item.thumbnail_filepath
      assert back.subtitle_filepaths == media_item.subtitle_filepaths
      assert back.missing_filepaths == nil
    end

    test "finds a video that was converted to another type" do
      media_item = media_item_with_attachments()
      converted = Path.rootname(media_item.media_filepath) <> ".mkv"
      File.rename!(media_item.media_filepath, converted)

      assert [updated] = FileSyncing.sync_file_presence_on_disk([media_item])
      assert updated.media_filepath == converted
      assert updated.media_size_bytes == File.stat!(converted).size
    end

    test "doesn't bring back files that were deleted in the app" do
      stub(UserScriptRunnerMock, :run, fn _, _ -> {:ok, "", 0} end)
      media_item = media_item_with_attachments()
      File.rename!(media_item.media_filepath, media_item.media_filepath <> ".away")
      [gone] = FileSyncing.sync_file_presence_on_disk([media_item])
      {:ok, deleted} = Pinchflat.Media.delete_media_files(gone)
      File.rename!(media_item.media_filepath <> ".away", media_item.media_filepath)

      assert [still_gone] = FileSyncing.sync_file_presence_on_disk([deleted])
      refute still_gone.media_filepath
    end

    test "removes attributes whose files are missing" do
      media_item = media_item_fixture(%{media_filepath: "/tmp/missing_file.mp4"})

      assert media_item.media_filepath
      assert [updated_media_item] = FileSyncing.sync_file_presence_on_disk([media_item])
      refute updated_media_item.media_filepath
    end

    test "doesn't remove attributes where the files still exist" do
      media_item = media_item_with_attachments()

      assert media_item.media_filepath
      assert [updated_media_item] = FileSyncing.sync_file_presence_on_disk([media_item])
      assert updated_media_item.media_filepath
    end

    test "doesn't touch other attributes if some are missing and some aren't" do
      media_item = media_item_with_attachments()
      File.rm(media_item.media_filepath)

      assert media_item.thumbnail_filepath
      assert media_item.media_filepath
      assert [updated_media_item] = FileSyncing.sync_file_presence_on_disk([media_item])
      assert updated_media_item.thumbnail_filepath
      refute updated_media_item.media_filepath
    end

    test "removes subtitle files that are missing" do
      media_item = media_item_fixture(%{subtitle_filepaths: [["en", "/tmp/missing_file.srt"]]})

      assert get_subtitle_filepath(media_item, "en")
      assert [updated_media_item] = FileSyncing.sync_file_presence_on_disk([media_item])
      refute get_subtitle_filepath(updated_media_item, "en")
    end

    test "doesn't remove subtitle files that still exist" do
      media_item = media_item_with_attachments()

      assert get_subtitle_filepath(media_item, "en")
      assert [updated_media_item] = FileSyncing.sync_file_presence_on_disk([media_item])
      assert get_subtitle_filepath(updated_media_item, "en")
    end
  end

  defp get_subtitle_filepath(media_item, language) do
    Enum.reduce_while(media_item.subtitle_filepaths, nil, fn [lang, filepath], acc ->
      if lang == language do
        {:halt, filepath}
      else
        {:cont, acc}
      end
    end)
  end
end
