defmodule Pinchflat.Sources.SourceLink do
  @moduledoc """
  Makes sense of what someone types when they're asked for a channel or playlist: a link in any
  of the forms YouTube hands out, an @name, or just a name.
  """

  @youtube_hosts ~w(youtube.com www.youtube.com m.youtube.com music.youtube.com youtube-nocookie.com www.youtube-nocookie.com)

  # Pages of a channel that don't list its videos. The videos are on the channel itself.
  @other_channel_pages ~w(featured about community posts playlists search store releases podcasts courses)

  # The first part of an address that isn't a channel's name
  @not_channels ~w(feed results gaming premium shopping account hashtag trending reporthistory t s ads howyoutubeworks)

  @doc """
  Returns
    - {:ok, url} for something that looks like a channel or playlist
    - {:video, video_url, playlist_url | nil} for a single video, with the playlist it was opened
      from, if any
    - {:error, message} when it can't be one, and why
    - :empty
  """
  def parse(text) do
    text = text |> to_string() |> String.trim()

    cond do
      text == "" -> :empty
      text =~ ~r/^@[^\s\/]+$/ -> {:ok, channel_url(text)}
      looks_like_url?(text) -> parse_url(text)
      name = as_handle(text) -> {:ok, channel_url("@" <> name)}
      true -> {:error, "That doesn't look like a link. Open the channel on YouTube and copy its address."}
    end
  end

  defp looks_like_url?(text), do: text =~ ~r/^https?:\/\//i or text =~ ~r/^[^\s\/]+\.[a-z]{2,}(\/|\?|$)/i

  # "Mr Beast" -> "MrBeast", which is how most channels name themselves. The lookup shows which
  # channel it found, so a wrong guess is easy to see.
  defp as_handle(text) do
    name = String.replace(text, ~r/\s+/, "")

    if name =~ ~r/^[\p{L}\p{N}._-]{3,30}$/u, do: name
  end

  defp parse_url(text) do
    url = if text =~ ~r/^https?:\/\//i, do: text, else: "https://" <> text
    uri = URI.parse(url)
    host = String.downcase(uri.host || "")
    path = String.split(uri.path || "", "/", trim: true)
    query = decode_query(uri.query)

    cond do
      host in ["youtu.be", "www.youtu.be"] -> video(List.first(path), query)
      host in @youtube_hosts -> parse_youtube(path, query)
      # yt-dlp knows many other sites, so let it try
      true -> {:ok, url}
    end
  end

  defp parse_youtube(["watch" | _], %{"v" => id} = query), do: video(id, query)
  defp parse_youtube([kind, id | _], query) when kind in ~w(shorts live embed v), do: video(id, query)

  defp parse_youtube([page | _], %{"list" => list}) when page in ~w(playlist watch), do: {:ok, playlist_url(list)}
  defp parse_youtube(["playlist" | _], _query), do: incomplete()
  defp parse_youtube(["watch" | _], _query), do: incomplete()

  defp parse_youtube([], _query),
    do: {:error, "That's YouTube's home page. Open a channel or playlist there and copy its address."}

  defp parse_youtube([page | _], _query) when page in @not_channels,
    do: {:error, "That page isn't a channel or playlist. Open one on YouTube and copy its address."}

  # /@name, /channel/UC..., /c/name, /user/name and the old /name, maybe with a tab behind it
  defp parse_youtube(path, _query) do
    length = if hd(path) in ~w(channel c user), do: 2, else: 1

    case Enum.split(path, length) do
      {channel, [page | _]} when page not in @other_channel_pages -> {:ok, youtube_url(channel ++ [page])}
      {channel, _} -> {:ok, youtube_url(channel)}
    end
  end

  defp video(nil, _query), do: incomplete()

  defp video(id, query) do
    # Mixes (RD), Watch later (WL) and Liked videos (LL) belong to one viewer
    playlist =
      case query["list"] do
        list when is_binary(list) and list != "" ->
          if String.starts_with?(list, "RD") or list in ["WL", "LL"], do: nil, else: playlist_url(list)

        _ ->
          nil
      end

    {:video, "https://www.youtube.com/watch?v=#{URI.encode_www_form(id)}", playlist}
  end

  defp incomplete, do: {:error, "Part of that link is missing. Copy the whole address from YouTube."}

  defp channel_url(handle), do: youtube_url([handle])
  defp playlist_url(list), do: "https://www.youtube.com/playlist?list=#{URI.encode_www_form(list)}"
  defp youtube_url(parts), do: "https://www.youtube.com/" <> Enum.join(parts, "/")

  defp decode_query(nil), do: %{}

  defp decode_query(query) do
    URI.decode_query(query)
  rescue
    ArgumentError -> %{}
  end
end
