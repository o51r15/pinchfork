defmodule Pinchflat.Downloading.StagingPathsTest do
  use ExUnit.Case, async: true

  alias Pinchflat.Downloading.StagingPaths
  alias Pinchflat.Media.MediaItem

  test "yt-dlp's paths in the staging directory become the final ones" do
    media_item = %MediaItem{media_id: "abc-123"}
    staging = StagingPaths.staging_dir_for(media_item)
    downloads = Application.get_env(:pinchflat, :media_directory)

    output = %{
      "filepath" => "#{downloads}/Chan/x.mp4",
      "title" => "about /downloads-staging/abc-123/",
      "thumbnails" => [%{"filepath" => "#{staging}/Chan/x.jpg"}, %{"url" => "u", "width" => 5}],
      "requested_subtitles" => %{"en" => %{"filepath" => "#{staging}/Chan/x.en.srt"}, "de" => nil}
    }

    assert StagingPaths.moved_to_final(output, media_item) == %{
             output
             | "thumbnails" => [%{"filepath" => "#{downloads}/Chan/x.jpg"}, %{"url" => "u", "width" => 5}],
               "requested_subtitles" => %{"en" => %{"filepath" => "#{downloads}/Chan/x.en.srt"}, "de" => nil}
           }
  end

  test "final_path/1 leaves other paths alone" do
    assert StagingPaths.final_path("/downloads/x.srt") == "/downloads/x.srt"
    assert StagingPaths.final_path(StagingPaths.staging_base() <> "/x") == StagingPaths.staging_base() <> "/x"
  end
end
