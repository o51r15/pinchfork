defmodule Pinchflat.PlatformTest do
  use ExUnit.Case, async: true

  alias Pinchflat.Platform

  @windows {:win32, :nt}
  @linux {:unix, :linux}

  describe "normalize_path/2" do
    test "turns Windows paths around" do
      assert Platform.normalize_path(~S(C:\Videos\a b.mp4), @windows) == "C:/Videos/a b.mp4"
      assert Platform.normalize_path(~S(\\nas\media\a.mp4), @windows) == "//nas/media/a.mp4"
      assert Platform.normalize_path(~S(\\?\C:\Videos\a.mp4), @windows) == "C:/Videos/a.mp4"
      assert Platform.normalize_path(~S(\\?\UNC\nas\media\a.mp4), @windows) == "//nas/media/a.mp4"
      assert Platform.normalize_path(nil, @windows) == nil
    end

    test "leaves a Linux path alone, where a backslash can be part of a name" do
      assert Platform.normalize_path(~S(/downloads/AC\DC.mp4), @linux) == ~S(/downloads/AC\DC.mp4)
    end
  end

  describe "normalize_paths/2" do
    @metadata %{
      "filepath" => ~S(C:\a.mp4),
      "title" => ~S(AC\DC),
      "thumbnails" => [%{"filepath" => ~S(C:\a.jpg)}, %{"url" => "x"}],
      "requested_subtitles" => %{"en" => %{"filepath" => ~S(C:\a.srt)}}
    }

    test "finds every path on Windows and nothing else" do
      assert Platform.normalize_paths(@metadata, @windows) == %{
               "filepath" => "C:/a.mp4",
               "title" => ~S(AC\DC),
               "thumbnails" => [%{"filepath" => "C:/a.jpg"}, %{"url" => "x"}],
               "requested_subtitles" => %{"en" => %{"filepath" => "C:/a.srt"}}
             }
    end

    test "changes nothing on Linux" do
      assert Platform.normalize_paths(@metadata, @linux) == @metadata
    end
  end
end
