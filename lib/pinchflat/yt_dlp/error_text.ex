defmodule Pinchflat.YtDlp.ErrorText do
  @moduledoc """
  Says what went wrong in one sentence a person can use, instead of yt-dlp's own output. The
  original stays available next to it, for bug reports.
  """

  # First match wins, so the specific ones come before the general ones
  @explanations [
    {~r/isn't suitable for download yet/i, "It's live right now, or YouTube is still processing it."},
    {~r/couldn't be saved to the library/i, "It was downloaded, but Pinchfork couldn't add it to the library."},
    {~r/premieres in|live event will begin|premiere will begin/i, "It hasn't been released yet."},
    {~r/confirm you.{1,3}re not a bot|HTTP Error 429|too many requests|rate.?limit/i,
     "YouTube is refusing requests from your internet address for now. Wait a few hours. If it keeps happening, raise " <>
       "the pause between requests in Settings › Downloads."},
    {~r/members.only|available to this channel's members|join this channel/i,
     "It's only for the channel's paying members. That needs a cookies file from an account that's a member."},
    {~r/private video/i, "The video is private."},
    {~r/playlist does not exist|private playlist/i,
     "The playlist is private or was deleted. A private one needs a cookies file from its owner."},
    {~r/confirm your age|age.restricted|inappropriate for some users/i,
     "It has an age limit. That needs a cookies file from an account that's old enough."},
    {~r/not (made this video )?available in your (country|region)|blocked it in your country/i,
     "It can't be watched in your country."},
    {~r/requires payment|rent(ed)? this|purchase/i, "It has to be bought or rented."},
    {~r/has been removed|account.*terminated|no longer available/i, "It was removed from YouTube."},
    {~r/no space left|disk quota/i, "The disk is full."},
    {~r/permission denied|read-only file system/i, "Pinchfork isn't allowed to write to the downloads folder."},
    {~r/PO Token|youtubepot/i,
     "YouTube asked for a token and the token server didn't give one. Check it on System › Status."},
    {~r/requested format is not available|no video formats/i,
     "YouTube didn't offer a file that fits. This usually fixes itself; an update to yt-dlp can help too."},
    {~r/HTTP Error 404|requested entity was not found|does not exist|this channel is not available/i,
     "There's nothing at that address. Check it for a typo."},
    {~r/HTTP Error 403/i, "YouTube refused the download. This usually passes; Pinchfork tries again by itself."},
    {~r/name resolution|resolve host|network is unreachable|connection (refused|reset|aborted)|timed out|unable to connect/i,
     "Pinchfork couldn't reach YouTube. Check that this computer has internet access."},
    {~r/video unavailable|not available|unavailable/i, "The video isn't available."},
    {~r/communicate with sponsorblock/i, "SponsorBlock didn't answer."},
    {~r/unsupported url|not a valid url/i, "That link isn't supported."}
  ]

  @doc """
  One plain sentence for a yt-dlp message, or a general one if the message isn't known.

  Returns binary()
  """
  def explain(message, general \\ "Something went wrong at YouTube or with the download.") do
    message = relevant_part(to_string(message))

    Enum.find_value(@explanations, general, fn {pattern, text} -> if message =~ pattern, do: text end)
  end

  # YouTube turning down this internet address for a while, whatever the video. In yt-dlp's words:
  # "Sign in to confirm you're not a bot", "This content isn't available, try again later. The
  # current session has been rate-limited", "HTTP Error 429" and "requiring a captcha challenge".
  @temporary_block ~r/confirm you.{1,3}re not a bot|try again later|rate.?limited|HTTP Error 429|too many requests|captcha challenge/i

  @doc """
  Whether a yt-dlp message says YouTube is refusing requests for now, which passes by itself.
  Only looks at the error: a warning like that can come before an error that does count.

  Returns boolean()
  """
  def temporary_block?(message), do: relevant_part(to_string(message)) =~ @temporary_block

  # Warnings about retries come before the error that counts
  defp relevant_part(message) do
    case Regex.scan(~r/ERROR:.*/s, message) do
      [] -> message
      [[error] | _] -> error
    end
  end
end
