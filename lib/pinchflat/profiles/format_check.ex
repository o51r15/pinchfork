defmodule Pinchflat.Profiles.FormatCheck do
  @moduledoc """
  Tries a custom format on a real video, without downloading it, and says what it would pick.
  """

  alias Pinchflat.Sources
  alias Pinchflat.Sources.Source
  alias Pinchflat.YtDlp.ErrorText
  alias Pinchflat.Downloading.DownloadOptionBuilder

  @output_template "%(.{title,format_id,width,height,vcodec,acodec,language,protocol,filesize,filesize_approx})j"

  # The start of yt-dlp's codec names -> what people know them as
  @codecs [
    {"avc", "H.264"},
    {"hev", "H.265"},
    {"hvc", "H.265"},
    {"vp9", "VP9"},
    {"vp09", "VP9"},
    {"av01", "AV1"},
    {"mp4a", "AAC"},
    {"opus", "Opus"},
    {"ec-3", "Dolby Digital Plus"},
    {"ac-3", "Dolby Digital"}
  ]

  @doc """
  Asks yt-dlp what `selector` picks for the video at `url`, with the options a download would get.

  Options:
    - :profile_id - the media profile, for its yt-dlp config file (nil for a new one)
    - :source - the source the video is from, for its video client and cookies (or nil)

  Returns {:ok, %{title: binary(), picked: binary(), formats: binary(), warning: binary() | nil}}
  | {:error, binary()}, with a message to show.
  """
  def run(url, selector, opts \\ []) do
    source = opts[:source] || %Source{}
    options = DownloadOptionBuilder.build_format_check_options(selector, opts[:profile_id], source)

    addl_opts = [
      use_cookies: opts[:source] != nil and Sources.use_cookies?(source, :downloading),
      skip_sleep_interval: true
    ]

    if web_link?(url) do
      url
      |> backend_runner().run(:check_format, options, @output_template, addl_opts)
      |> parse()
    else
      {:error, "Paste a link to a video first."}
    end
  end

  defp parse({:ok, output}) do
    output
    |> String.split("\n", trim: true)
    |> Enum.map(&Phoenix.json_library().decode/1)
    |> case do
      [{:ok, picked}] ->
        {:ok,
         %{
           title: picked["title"],
           picked: describe(picked),
           formats: picked["format_id"],
           warning: warning(picked)
         }}

      # Like "bestvideo,bestaudio": that's separate files, and Pinchfork keeps track of one per video
      [{:ok, _}, {:ok, _} | _] = files ->
        {:error,
         "This picks #{length(files)} separate files. Pinchfork needs one: use + to put video and audio together, not a comma."}

      _ ->
        {:error, "YouTube didn't say what this picks. Try it again."}
    end
  end

  defp parse({:error, output, _status}) do
    message = to_string(output)

    cond do
      message =~ ~r/Invalid (format|filter) specification/ ->
        {:error, "yt-dlp can't read this format. Check it for a typo, like a missing bracket."}

      message =~ ~r/requested format is not available/i ->
        {:error, "Nothing in this video fits. End the format with /best, so a video like this one still downloads."}

      true ->
        {:error, ErrorText.explain(message, "The test didn't work. yt-dlp gave an error Pinchfork doesn't know.")}
    end
  end

  defp describe(picked) do
    video =
      has?(picked["vcodec"]) &&
        String.trim("#{picked["height"] && "#{picked["height"]}p "}#{codec(picked["vcodec"])} video")

    audio = has?(picked["acodec"]) && "#{codec(picked["acodec"])} audio#{language(picked["language"])}"
    what = [video, audio] |> Enum.filter(& &1) |> Enum.join(" with ")

    Enum.join([if(what == "", do: "One file", else: what) | size(picked)], ", ")
  end

  defp warning(picked) do
    cond do
      not has?(picked["acodec"]) and has?(picked["vcodec"]) -> "There's no sound in this. Add +bestaudio."
      not has?(picked["vcodec"]) and has?(picked["acodec"]) -> "There's no picture in this, only sound."
      true -> nil
    end
  end

  # yt-dlp says "none" when it's known to be missing. Not knowing is something else.
  defp has?("none"), do: false
  defp has?(_), do: true

  defp codec(nil), do: ""

  defp codec(name) do
    Enum.find_value(@codecs, name, fn {start, label} -> if String.starts_with?(name, start), do: label end)
  end

  defp language(nil), do: ""
  defp language(code), do: " (#{code})"

  # For streams sent in pieces (m3u8), the size comes from the highest bitrate they can reach.
  # That's easily four times the real size, so it's better left out.
  defp size(picked) do
    bytes = picked["filesize"] || picked["filesize_approx"]

    if is_number(bytes) and not String.contains?(to_string(picked["protocol"]), "m3u8"),
      do: ["about #{megabytes(bytes)}"],
      else: ["size unknown"]
  end

  defp megabytes(bytes) when bytes >= 1024 * 1024 * 1024, do: "#{Float.round(bytes / 1024 / 1024 / 1024, 1)} GB"
  defp megabytes(bytes), do: "#{max(1, round(bytes / 1024 / 1024))} MB"

  # Anything else could be read by yt-dlp as an option
  defp web_link?(url) do
    uri = URI.parse(to_string(url))
    uri.scheme in ["http", "https"] and uri.host not in [nil, ""]
  end

  defp backend_runner do
    # This approach lets us mock the command for testing
    Application.get_env(:pinchflat, :yt_dlp_runner)
  end
end
