defmodule Pinchflat.Sources.SourceLinkTest do
  use ExUnit.Case, async: true

  alias Pinchflat.Sources.SourceLink

  @channel "https://www.youtube.com/@veritasium"

  test "understands a channel however it's written" do
    for text <- [
          "@veritasium",
          " @veritasium ",
          "veritasium",
          "youtube.com/@veritasium",
          "www.youtube.com/@veritasium",
          "http://m.youtube.com/@veritasium",
          "https://www.youtube.com/@veritasium?si=abc123",
          "https://www.youtube.com/@veritasium/",
          "https://www.youtube.com/@veritasium/featured",
          "https://www.youtube.com/@veritasium/about"
        ] do
      assert {text, SourceLink.parse(text)} == {text, {:ok, @channel}}
    end

    assert SourceLink.parse("Mr Beast") == {:ok, "https://www.youtube.com/@MrBeast"}
    assert SourceLink.parse("youtube.com/channel/UC123/about") == {:ok, "https://www.youtube.com/channel/UC123"}
    assert SourceLink.parse("youtube.com/c/Name") == {:ok, "https://www.youtube.com/c/Name"}
  end

  test "keeps a tab that lists videos" do
    assert SourceLink.parse(@channel <> "/videos") == {:ok, @channel <> "/videos"}
    assert SourceLink.parse(@channel <> "/shorts") == {:ok, @channel <> "/shorts"}
  end

  test "understands playlists" do
    playlist = "https://www.youtube.com/playlist?list=PL123"

    assert SourceLink.parse("https://www.youtube.com/playlist?list=PL123&si=x") == {:ok, playlist}
    assert SourceLink.parse("youtube.com/watch?list=PL123") == {:ok, playlist}
  end

  test "recognizes a single video, and the playlist it was opened from" do
    video = "https://www.youtube.com/watch?v=abc"

    for text <- [
          "https://youtu.be/abc?si=x",
          "youtube.com/watch?v=abc&t=10s",
          "https://www.youtube.com/shorts/abc",
          "youtube.com/live/abc"
        ] do
      assert {text, SourceLink.parse(text)} == {text, {:video, video, nil}}
    end

    assert SourceLink.parse("https://www.youtube.com/watch?v=abc&list=PL123&index=2") ==
             {:video, video, "https://www.youtube.com/playlist?list=PL123"}

    # A mix or Watch later is only there for the person who has it open
    assert SourceLink.parse("https://www.youtube.com/watch?v=abc&list=RDabc") == {:video, video, nil}
    assert SourceLink.parse("https://www.youtube.com/watch?v=abc&list=WL") == {:video, video, nil}
  end

  test "says what's wrong with anything else" do
    assert {:error, "That's YouTube's home page." <> _} = SourceLink.parse("https://www.youtube.com/")
    assert {:error, "That page isn't a channel" <> _} = SourceLink.parse("https://www.youtube.com/feed/subscriptions")
    assert {:error, "Part of that link is missing." <> _} = SourceLink.parse("https://www.youtube.com/playlist")
    assert {:error, "That doesn't look like a link." <> _} = SourceLink.parse("what's a link?")
    assert SourceLink.parse("  ") == :empty
    assert SourceLink.parse(nil) == :empty
  end

  test "leaves other sites to yt-dlp" do
    assert SourceLink.parse("vimeo.com/channels/staffpicks") == {:ok, "https://vimeo.com/channels/staffpicks"}
  end
end
