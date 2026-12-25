defmodule Pinchflat.Media.FileSyncing do
  @moduledoc """
  Functions for ensuring file state is accurately reflected in the database.
  """

  import Ecto.Query, warn: false

  alias Pinchflat.Repo
  alias Pinchflat.Media
  alias Pinchflat.Sources.Source
  alias Pinchflat.Utils.MapUtils
  alias Pinchflat.Media.MediaItem
  alias Pinchflat.Downloading.StagingPaths
  alias Pinchflat.Utils.FilesystemUtils, as: FSUtils

  @media_extensions ~w(.mkv .mp4 .m4v .webm .mov .avi .ts .m4a .mp3 .opus .ogg .flac .aac .wav)

  @doc """
  Deletes files that are no longer needed by a media item.

  This means that if a media item has been updated, the old and new versions
  can be passed and any files that are no longer needed will be deleted.

  An example is a video that gets its quality upgraded and its name changes
  between original download and re-download. The old file will exist on-disk
  with the old name but the database entry will point to the new file. This
  function can be used to delete the old file in this case.

  Returns :ok
  """
  def delete_outdated_files(old_media_item, new_media_item) do
    non_subtitle_keys = MediaItem.filepath_attributes() -- [:subtitle_filepaths]

    old_non_subtitles = Map.take(old_media_item, non_subtitle_keys)
    old_subtitles = MapUtils.from_nested_list(old_media_item.subtitle_filepaths)
    new_non_subtitles = Map.take(new_media_item, non_subtitle_keys)
    new_subtitles = MapUtils.from_nested_list(new_media_item.subtitle_filepaths)

    handle_file_deletion(old_non_subtitles, new_non_subtitles)
    handle_file_deletion(old_subtitles, new_subtitles)

    :ok
  end

  @doc """
  Finds a video file, even if another program converted it: same folder and name, another
  type (an .mp4 that's an .mkv now).

  Returns binary() | nil
  """
  def locate(nil), do: nil

  def locate(filepath) do
    if File.exists?(filepath) do
      filepath
    else
      rootname = Path.rootname(filepath)

      Enum.find_value(@media_extensions, fn extension ->
        candidate = rootname <> extension

        if File.exists?(candidate), do: candidate
      end)
    end
  end

  @doc """
  Looks at a source's downloaded files without changing anything, to see whether a sync is safe.
  A drive that's offline looks just like every file having been deleted.

  Returns
    - {:ok, %{downloaded: integer(), missing: integer()}}
    - {:error, :folder_unavailable} when the downloads folder is gone or empty
    - {:error, {:mostly_missing, %{downloaded: integer(), missing: integer()}}}
  """
  def check(%Source{} = source) do
    filepaths =
      Repo.all(
        from(m in MediaItem,
          where: m.source_id == ^source.id and not is_nil(m.media_filepath),
          select: m.media_filepath
        )
      )

    if filepaths != [] and not media_folder_available?() do
      {:error, :folder_unavailable}
    else
      counts = %{downloaded: length(filepaths), missing: Enum.count(filepaths, &(locate(&1) == nil))}

      if counts.missing >= 3 and counts.missing * 2 >= counts.downloaded,
        do: {:error, {:mostly_missing, counts}},
        else: {:ok, counts}
    end
  end

  @doc """
  Whether the downloads folder is there and has something in it. Pinchfork writes a file of its
  own there at startup, which doesn't count.

  Returns boolean()
  """
  def media_folder_available? do
    case File.ls(Application.get_env(:pinchflat, :media_directory)) do
      {:ok, entries} -> entries -- [".keep", ".pinchfork-write-test"] != []
      _ -> false
    end
  end

  @doc """
  For someone who emptied the downloads folder on purpose: leaves a small file in it, so it no
  longer looks like a drive that isn't there.

  Returns :ok | {:error, atom()}
  """
  def confirm_media_folder do
    :pinchflat
    |> Application.get_env(:media_directory)
    |> Path.join(".pinchfork")
    |> File.write("Pinchfork downloads videos to this folder.\n")
  end

  @doc """
  Makes the database match the files on disk for a list of media items:

    - files that are gone are cleared, but where they were is remembered
    - files that are back at a remembered place are matched up again
    - a video that was converted to another type is found under its new name

  returns [%MediaItem{}]
  """
  def sync_file_presence_on_disk(media_items) do
    Enum.map(media_items, fn media_item ->
      new_attributes = sync_media_item_files(media_item)
      # Doing this one-by-one instead of batching since this process
      # can take time and a batch could let MediaItem state get out of sync
      {:ok, updated_media_item} = Media.update_media_item(media_item, new_attributes)

      updated_media_item
    end)
  end

  @doc """
  Goes through every downloaded video and corrects what can be corrected without guessing: the
  name of a video that was converted to another type, a size that was never recorded, and
  thumbnails and subtitles that weren't recorded right (before version 0.6.6, with LOCALTEMP on).
  Never marks anything as missing.

  Returns the number of videos corrected :: integer()
  """
  def repair_all do
    from(m in MediaItem,
      where: not is_nil(m.media_filepath),
      select: struct(m, [:id, :media_filepath, :media_size_bytes, :thumbnail_filepath, :subtitle_filepaths])
    )
    |> Repo.all()
    |> Enum.count(&repair/1)
  end

  # Writes only what's wrong, straight to the row: the list can be long, and a download may
  # be changing the rest of the video at the same time
  defp repair(media_item) do
    case locate(media_item.media_filepath) do
      nil ->
        false

      filepath ->
        renamed? = filepath != media_item.media_filepath

        attrs = [
          media_filepath: filepath,
          media_size_bytes: if(renamed?, do: nil, else: media_item.media_size_bytes) || file_size(filepath),
          thumbnail_filepath: media_item.thumbnail_filepath || thumbnail_of(media_item.media_filepath),
          subtitle_filepaths: out_of_staging(media_item.subtitle_filepaths)
        ]

        case Enum.reject(attrs, fn {key, value} -> Map.get(media_item, key) == value end) do
          [] ->
            false

          changes ->
            {count, _} =
              from(m in MediaItem, where: m.id == ^media_item.id and m.media_filepath == ^media_item.media_filepath)
              |> Repo.update_all(set: changes)

            count == 1
        end
    end
  end

  # The name DownloadOptionBuilder gives a video's thumbnail
  defp thumbnail_of(media_filepath), do: existing(Path.rootname(media_filepath) <> "-thumb.jpg")

  # Subtitles that are only put inside the video are gone from the disk, so those are left out
  defp out_of_staging(subtitles) do
    Enum.flat_map(subtitles || [], fn [language, filepath] ->
      final = filepath && StagingPaths.final_path(filepath)
      if final == filepath or existing(final), do: [[language, final]], else: []
    end)
  end

  defp handle_file_deletion(old_attributes, new_attributes) do
    # The logic:
    #   - A file should only be deleted if it exists and the new file is different
    #   - The new attributes are the ones we're interested in keeping
    #   - If the old attributes have a key that doesn't exist in the new attributes, don't touch it.
    #     This is good for archiving but may be unpopular for other users so this may change.

    Enum.each(new_attributes, fn {key, new_filepath} ->
      old_filepath = Map.get(old_attributes, key)
      files_have_changed = old_filepath && new_filepath && old_filepath != new_filepath
      files_exist_on_disk = files_have_changed && File.exists?(old_filepath) && File.exists?(new_filepath)

      if files_exist_on_disk && !FSUtils.filepaths_reference_same_file?(old_filepath, new_filepath) do
        FSUtils.delete_file_and_remove_empty_directories(old_filepath)
      end
    end)
  end

  defp sync_media_item_files(media_item) do
    remembered = media_item.missing_filepaths || %{}
    single_keys = MediaItem.filepath_attributes() -- [:subtitle_filepaths]

    {attrs, missing} =
      Enum.reduce(single_keys, {%{}, %{}}, fn key, {attrs, missing} ->
        known = Map.get(media_item, key) || remembered[to_string(key)]
        found = if key == :media_filepath, do: locate(known), else: existing(known)

        missing = if known && !found, do: Map.put(missing, to_string(key), known), else: missing

        {Map.put(attrs, key, found), missing}
      end)

    subtitles =
      Map.merge(
        MapUtils.from_nested_list(remembered["subtitle_filepaths"] || []),
        MapUtils.from_nested_list(media_item.subtitle_filepaths)
      )

    {found_subtitles, missing_subtitles} =
      subtitles
      |> Enum.sort()
      |> Enum.map(fn {language, filepath} -> [language, filepath] end)
      |> Enum.split_with(fn [_language, filepath] -> existing(filepath) end)

    missing =
      if missing_subtitles == [], do: missing, else: Map.put(missing, "subtitle_filepaths", missing_subtitles)

    Map.merge(attrs, %{
      subtitle_filepaths: found_subtitles,
      missing_filepaths: if(missing == %{}, do: nil, else: missing),
      media_size_bytes: file_size(attrs.media_filepath) || media_item.media_size_bytes
    })
  end

  defp existing(nil), do: nil
  defp existing(filepath), do: if(File.exists?(filepath), do: filepath)

  defp file_size(nil), do: nil

  defp file_size(filepath) do
    case File.stat(filepath) do
      {:ok, %{size: size}} -> size
      _ -> nil
    end
  end
end
