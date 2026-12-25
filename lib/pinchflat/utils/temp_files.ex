defmodule Pinchflat.Utils.TempFiles do
  @moduledoc """
  Cleans up the files made by `FilesystemUtils.generate_metadata_tmpfile/1`.

  Whoever makes one deletes it when it's done. This is for what's left over: a crash, or a file
  that was still being followed.
  """

  # yt-dlp's cache lives in the same folder and looks after itself
  @keep ["yt-dlp-cache"]

  @doc """
  Deletes everything. Only safe before anything has started.

  Returns :ok
  """
  def delete_all do
    for entry <- entries(), do: File.rm_rf(entry)
    :ok
  end

  @doc """
  Deletes files that nothing has written to for a while, and the folders that leaves empty.

  Returns the number of files deleted :: integer()
  """
  def delete_older_than(hours: hours) do
    cutoff = System.os_time(:second) - hours * 3600

    entries()
    |> Enum.map(&clean(&1, cutoff))
    |> Enum.sum()
  end

  @doc """
  yt-dlp unpacks itself into a folder of 85 MB in the system's temporary folder, and deletes it
  when it's done. When it's stopped halfway (a cancelled download, a page
  that was closed), it stays. Nothing runs for as long as two days, so older ones are leftovers.

  Returns the number of folders deleted :: integer()
  """
  def delete_unpacked_programs(opts \\ []) do
    cutoff = System.os_time(:second) - Keyword.get(opts, :hours, 48) * 3600
    directory = Keyword.get(opts, :directory, System.tmp_dir!())

    directory
    |> Path.join("_MEI*")
    |> Path.wildcard()
    |> Enum.count(fn path ->
      match?({:ok, %{type: :directory, mtime: mtime}} when mtime <= cutoff, File.lstat(path, time: :posix)) and
        match?({:ok, _}, File.rm_rf(path))
    end)
  end

  defp clean(path, cutoff) do
    case File.lstat(path, time: :posix) do
      {:ok, %{type: :directory}} ->
        count = path |> File.ls!() |> Enum.map(&clean(Path.join(path, &1), cutoff)) |> Enum.sum()
        # Fails, and rightly so, when there's still something in it
        File.rmdir(path)
        count

      {:ok, %{mtime: mtime}} when mtime < cutoff ->
        if File.rm(path) == :ok, do: 1, else: 0

      _ ->
        0
    end
  end

  defp entries do
    directory = Application.get_env(:pinchflat, :tmpfile_directory)

    case File.ls(directory) do
      {:ok, names} -> for name <- names, name not in @keep, do: Path.join(directory, name)
      _ -> []
    end
  end
end
