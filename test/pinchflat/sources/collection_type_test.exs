defmodule Pinchflat.Sources.CollectionTypeTest do
  use ExUnit.Case, async: true

  alias Pinchflat.Sources.CollectionType

  @channel_id "UCHnyfMqiRRG1u-2MsSQLbXA"
  @other_channel_id "UCL44k-cLrlsdr7PYuMU4yIw"
  @handle_url "https://www.youtube.com/@veritasium"
  @playlist_url "https://www.youtube.com/playlist?list=PLkahZjV5wKe8w4GH8n7lDlYVeo0xZqB9C"

  defp details(attrs) do
    Map.merge(
      %{
        channel_id: @channel_id,
        channel_name: "Veritasium",
        playlist_id: @channel_id,
        playlist_name: "Veritasium - Videos",
        playlist_channel: "Veritasium",
        playlist_channel_id: @channel_id
      },
      Map.new(attrs)
    )
  end

  # What yt-dlp says when YouTube holds back the first video's details
  defp blocked_details(attrs \\ []), do: details(Keyword.merge([channel_id: nil, channel_name: nil], attrs))

  describe "resolve/3 with a channel" do
    test "is a channel in every way YouTube writes its address" do
      for path <-
            ~w(@veritasium @veritasium/videos @veritasium/shorts channel/#{@channel_id} c/veritasium user/1veritasium),
          host <- ~w(https://www.youtube.com https://youtube.com https://m.youtube.com),
          details <- [details([]), blocked_details()] do
        assert CollectionType.resolve("#{host}/#{path}", details) ==
                 %{type: :channel, id: @channel_id, name: "Veritasium"}
      end
    end

    test "is a channel at an address that doesn't tell, by the page's ID" do
      assert %{type: :channel, id: @channel_id} =
               CollectionType.resolve("https://www.youtube.com/veritasium", blocked_details())
    end

    test "makes do without the page's channel, which older yt-dlp versions don't give" do
      details = blocked_details() |> Map.drop([:playlist_channel, :playlist_channel_id])

      assert CollectionType.resolve(@handle_url, details) == %{type: :channel, id: @channel_id, name: "Veritasium"}
    end

    test "isn't thrown off by a first video that's on someone else's channel" do
      details = details(channel_id: @other_channel_id, channel_name: "Veritasium and That Chapter")

      assert CollectionType.resolve(@handle_url, details) == %{type: :channel, id: @channel_id, name: "Veritasium"}
    end

    test "uses the first video's channel when the page only has its @name for an ID" do
      details = details(playlist_id: "@veritasium", playlist_channel_id: nil)

      assert %{type: :channel, id: @channel_id} = CollectionType.resolve(@handle_url, details)
    end
  end

  describe "resolve/3 with a playlist" do
    test "is a playlist, whatever is known about its first video" do
      for details <- [details([]), blocked_details()] do
        details = %{details | playlist_id: "PLkahZjV5wKe8", playlist_name: "Physics"}

        assert CollectionType.resolve(@playlist_url, details) ==
                 %{type: :playlist, id: "PLkahZjV5wKe8", name: "Physics"}
      end
    end

    test "is a playlist on other sites, also when neither has an ID" do
      details = %{channel_id: nil, channel_name: nil, playlist_id: nil, playlist_name: "Album"}

      assert %{type: :playlist} = CollectionType.resolve("https://example.com/album", details)
    end
  end

  describe "resolve/3 with a type picked by hand" do
    test "goes with what was picked" do
      assert CollectionType.resolve(@handle_url, details([]), :playlist) ==
               %{type: :playlist, id: @channel_id, name: "Veritasium - Videos"}

      details = details(playlist_id: "something", playlist_channel_id: nil)
      assert %{type: :playlist} = CollectionType.resolve("https://example.com/x", details)
      assert %{type: :channel, id: @channel_id} = CollectionType.resolve("https://example.com/x", details, :channel)
    end

    test "a link to a playlist can't be a channel" do
      details = details(playlist_id: "PLkahZjV5wKe8", playlist_name: "Physics")

      assert %{type: :playlist, id: "PLkahZjV5wKe8"} = CollectionType.resolve(@playlist_url, details, :channel)
      refute CollectionType.choosable?(@playlist_url)
      assert CollectionType.choosable?(@handle_url)
    end
  end
end
