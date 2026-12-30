defmodule Pinchflat.Sources.CollectionType do
  @moduledoc """
  Tells whether a link is a channel or a playlist, and which ID and name go with it.

  yt-dlp only describes the first video of what's behind a link. When YouTube holds back that
  video's details (it does so when it thinks someone sends too many requests), its channel is
  missing, and comparing it with the page's ID makes a channel look like a playlist. So the link
  itself comes first, then the page's own ID, and the first video only when nothing else tells.
  """

  @youtube_hosts ~w(youtube.com www.youtube.com m.youtube.com music.youtube.com)
  # The first part of a YouTube address that's followed by a channel's ID or name
  @channel_pages ~w(channel c user)

  @doc """
  Works out the type, ID and name from a `MediaCollection.get_source_details/3` result.

  `chosen` is the type someone picked by hand (or nil). It wins, except that a link to a
  playlist can't be a channel.

  Returns %{type: :channel | :playlist, id: binary() | nil, name: binary() | nil}
  """
  def resolve(url, details, chosen \\ nil) do
    case type(url, details, chosen) do
      :channel -> %{type: :channel, id: channel_id(details), name: channel_name(details)}
      :playlist -> %{type: :playlist, id: details.playlist_id, name: details.playlist_name}
    end
  end

  @doc """
  Whether picking the type by hand makes sense for this link. It doesn't for a link to a playlist.

  Returns boolean()
  """
  def choosable?(url), do: type_from_url(url) != :playlist

  defp type(url, details, chosen) do
    from_url = type_from_url(url)

    cond do
      from_url == :playlist -> :playlist
      chosen in [:channel, :playlist] -> chosen
      from_url == :channel -> :channel
      channel_id?(details.playlist_id) -> :channel
      is_binary(details.playlist_id) and details.playlist_id == details.channel_id -> :channel
      true -> :playlist
    end
  end

  defp type_from_url(url) do
    uri = URI.parse(to_string(url))

    if String.downcase(uri.host || "") in @youtube_hosts do
      case String.split(uri.path || "", "/", trim: true) do
        ["playlist" | _] -> :playlist
        ["@" <> _ | _] -> :channel
        [page, _id | _] when page in @channel_pages -> :channel
        _ -> nil
      end
    end
  end

  # The page's own IDs before the first video's: a video made with others can be on another channel
  defp channel_id(details) do
    ids = [details[:playlist_channel_id], details.playlist_id, details.channel_id]

    Enum.find(ids, &channel_id?/1) || details.channel_id || details.playlist_id
  end

  # Without either name there's only the title of the tab, like "Veritasium - Videos"
  defp channel_name(details) do
    details[:playlist_channel] || details.channel_name ||
      (details.playlist_name && String.replace(details.playlist_name, ~r/ - (Videos|Shorts|Live)$/, ""))
  end

  defp channel_id?(id), do: is_binary(id) and id =~ ~r/^UC[\w-]{22}$/
end
