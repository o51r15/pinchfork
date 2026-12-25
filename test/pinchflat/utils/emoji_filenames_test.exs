defmodule Pinchflat.Utils.EmojiFilenamesTest do
  use ExUnit.Case, async: true

  # Nothing special on Linux. On Windows, Erlang can't do this by itself: see
  # tooling/windows/patch_file_module.exs

  @moduletag :tmp_dir
  @name "Best goals ⚽🎬👩‍👩‍👧 日本 é.mp4"

  test "files and folders with emoji in their name work", %{tmp_dir: tmp_dir} do
    folder = Path.join(tmp_dir, "📺 Channel")
    path = Path.join(folder, @name)

    assert :ok = File.mkdir_p(folder)
    assert :ok = File.write(path, "hello")
    assert {:ok, ["📺 Channel"]} = File.ls(tmp_dir)
    assert {:ok, [@name]} = File.ls(folder)

    # Without the emoji it's another file
    refute File.exists?(Path.join(folder, "Best goals ⚽ 日本 é.mp4"))
    assert File.exists?(path)
    assert File.stat!(path).size == 5
    assert File.read!(path) == "hello"
    assert File.read!(String.to_charlist(path)) == "hello"
    assert Path.wildcard(Path.join(tmp_dir, "*/*.mp4")) |> Enum.map(&Path.basename/1) == [@name]
    assert File.open!(path, [:read, :raw, :binary], &:file.read(&1, 2)) == {:ok, "he"}

    assert :ok = File.cp(path, path <> ".copy")
    assert :ok = File.rename(path <> ".copy", Path.join(folder, "🎵.mp3"))
    assert File.read!(Path.join(folder, "🎵.mp3")) == "hello"

    assert :ok = File.rm(path)
    assert {:ok, _} = File.rm_rf(folder)
    assert {:ok, []} = File.ls(tmp_dir)
  end
end
