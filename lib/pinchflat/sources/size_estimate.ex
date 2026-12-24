defmodule Pinchflat.Sources.SizeEstimate do
  @moduledoc """
  What "All videos" would mean for a channel or playlist: how many videos, roughly how much disk
  space and roughly how long. Meant to prevent surprises, not to be exact.
  """

  # Megabytes per second of video, from what typical channels take up. A 1080p one measured
  # 0.24 over 16,000 seconds.
  @rates %{
    "4320p" => 2.5,
    "2160p" => 1.2,
    "1440p" => 0.6,
    "1080p" => 0.24,
    "720p" => 0.13,
    "480p" => 0.07,
    "360p" => 0.05,
    "audio" => 0.016
  }

  # What yt-dlp asks YouTube for each video it looks at, measured with a 60-second pause
  @requests_per_video 4

  @doc """
  Rounded so that it reads as the estimate it is.

  Returns bytes :: integer() | nil
  """
  def bytes(%{seconds: seconds, count: count, timed: timed}, resolution) when timed > 0 do
    rate = Map.get(@rates, to_string(resolution), @rates["1080p"])
    # Some entries have no length. Take them as average.
    megabytes = seconds / timed * count * rate

    round_to_one_digit(megabytes) * 1_000_000
  end

  def bytes(_counted, _resolution), do: nil

  @doc """
  How long going through that many videos takes, given the pause between requests.

  Returns hours :: integer() | nil when it's less than an hour
  """
  def hours(count, pause_seconds) do
    hours = round(count * (4 + @requests_per_video * pause_seconds) / 3600)

    if hours >= 1, do: hours
  end

  defp round_to_one_digit(megabytes) do
    step = 10 ** max(trunc(:math.log10(max(megabytes, 1))), 0)

    round(megabytes / step) * step
  end
end
