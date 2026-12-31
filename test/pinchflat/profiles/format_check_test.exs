defmodule Pinchflat.Profiles.FormatCheckTest do
  use Pinchflat.DataCase

  import Pinchflat.SourcesFixtures

  alias Pinchflat.Profiles.FormatCheck
  alias Pinchflat.Utils.FilesystemUtils

  @url "https://www.youtube.com/watch?v=hmjbRrRphhg"
  @selector "bestvideo[height<=1080]+bestaudio/best"

  defp picks(files) do
    output = files |> List.wrap() |> Enum.map_join("\n", &Jason.encode!/1)
    expect(YtDlpRunnerMock, :run, fn _url, :check_format, _opts, _ot, _addl -> {:ok, output <> "\n"} end)
    FormatCheck.run(@url, @selector)
  end

  defp fails(message) do
    expect(YtDlpRunnerMock, :run, fn _url, :check_format, _opts, _ot, _addl -> {:error, message, 1} end)
    {:error, text} = FormatCheck.run(@url, @selector)
    text
  end

  describe "run/3 when the format picks something" do
    test "says what in plain words" do
      assert {:ok, result} =
               picks(%{
                 title: "Ina Kenoyer",
                 format_id: "399+251-20",
                 height: 1080,
                 vcodec: "av01.0.08M.08",
                 acodec: "opus",
                 language: "en-US",
                 protocol: "https+https",
                 filesize_approx: 237_797_959
               })

      assert result == %{
               title: "Ina Kenoyer",
               picked: "1080p AV1 video with Opus audio (en-US), about 227 MB",
               formats: "399+251-20",
               warning: nil
             }
    end

    test "leaves out the size yt-dlp makes up for streams in pieces" do
      assert {:ok, %{picked: "1080p H.264 video with Opus audio, size unknown"}} =
               picks(%{
                 height: 1080,
                 vcodec: "avc1",
                 acodec: "opus",
                 protocol: "m3u8_native+https",
                 filesize_approx: 1.5e9
               })
    end

    test "warns when there's no sound or no picture" do
      assert {:ok, %{picked: "720p VP9 video, about 2.0 GB", warning: "There's no sound" <> _}} =
               picks(%{height: 720, vcodec: "vp9", acodec: "none", protocol: "https", filesize: 2 * 1024 ** 3})

      assert {:ok, %{picked: "AAC audio, size unknown", warning: "There's no picture" <> _}} =
               picks(%{vcodec: "none", acodec: "mp4a.40.2"})
    end

    test "separate files are a problem" do
      assert {:error, "This picks 2 separate files." <> _} =
               picks([%{format_id: "399", vcodec: "av01"}, %{format_id: "251", acodec: "opus"}])
    end
  end

  describe "run/3 when it doesn't" do
    test "explains a typo, a format nothing fits, and YouTube's own problems" do
      typo =
        "Traceback (most recent call last):\n  File x\nSyntaxError: Invalid format specification: Missing closing/opening brackets"

      assert fails(typo) =~ "can't read this format"
      assert fails("SyntaxError: Invalid filter specification 'height>abc'") =~ "can't read this format"

      assert fails("ERROR: [youtube] abc: Requested format is not available. Use --list-formats") =~
               "End the format with /best"

      assert fails("ERROR: [youtube] abc: Private video") == "The video is private."
      assert fails("ERROR: [youtube] abc: Sign in to confirm you’re not a bot") =~ "refusing requests"
    end

    test "only looks up web links" do
      for url <- ["", nil, "abc", "--exec=ls", "file:///etc/passwd"] do
        assert FormatCheck.run(url, @selector) == {:error, "Paste a link to a video first."}
      end
    end

    test "says so when there's no answer" do
      assert {:error, "YouTube didn't say" <> _} = picks([])
    end
  end

  describe "run/3 options" do
    test "are the ones a download would get, without downloading" do
      source = source_fixture(client_override: "web", cookie_behaviour: :disabled)
      base_dir = Path.join(Application.get_env(:pinchflat, :extras_directory), "yt-dlp-configs")
      profile_file = Path.join(base_dir, "media-profile-#{source.media_profile_id}-config.txt")
      FilesystemUtils.write_p!(profile_file, "-S lang,+size")
      on_exit(fn -> File.rm(profile_file) end)

      expect(YtDlpRunnerMock, :run, fn _url, :check_format, opts, _ot, addl ->
        assert :simulate in opts
        assert :skip_download in opts
        assert :no_playlist in opts
        assert {:format, @selector} in opts
        assert {:config_locations, profile_file} in opts
        assert Enum.any?(opts, &match?({:extractor_args, "youtube:player_client=" <> _}, &1))
        refute List.keymember?(Enum.filter(opts, &is_tuple/1), :format_sort, 0)
        assert addl == [use_cookies: false, skip_sleep_interval: true]

        {:error, "", 1}
      end)

      FormatCheck.run(@url, @selector, profile_id: source.media_profile_id, source: source)
    end
  end
end
