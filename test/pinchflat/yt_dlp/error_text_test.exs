defmodule Pinchflat.YtDlp.ErrorTextTest do
  use ExUnit.Case, async: true

  alias Pinchflat.YtDlp.ErrorText

  test "explains what yt-dlp says" do
    for {message, expected} <- [
          {"ERROR: [youtube] abc: Sign in to confirm you’re not a bot. Use --cookies", "refusing requests"},
          {"ERROR: [youtube] abc: Sign in to confirm your age. This video may be inappropriate for some users.",
           "age limit"},
          {"ERROR: [youtube] abc: Private video. Sign in if you've been granted access", "is private"},
          {"ERROR: [youtube] abc: The uploader has not made this video available in your country", "in your country"},
          {"ERROR: unable to download video data: HTTP Error 403: Forbidden", "refused the download"},
          {"ERROR: unable to write data: [Errno 28] No space left on device", "disk is full"},
          {"ERROR: [youtube:tab] Unable to download API page: [Errno -3] Temporary failure in name resolution",
           "internet access"},
          {"ERROR: [youtube] abc: Premieres in 3 days", "hasn't been released"}
        ] do
      assert ErrorText.explain(message) =~ expected
    end
  end

  test "goes by the error, not by the warnings before it" do
    message = "WARNING: HTTP Error 429 Retrying (1/3)... ERROR: [youtube] abc: Private video"

    assert ErrorText.explain(message) =~ "is private"
  end

  test "has something to say about anything" do
    assert ErrorText.explain("ERROR: xyzzy") =~ "Something went wrong"
    assert ErrorText.explain("ERROR: xyzzy", "Other") == "Other"
    assert ErrorText.explain(nil) =~ "Something went wrong"
  end
end
