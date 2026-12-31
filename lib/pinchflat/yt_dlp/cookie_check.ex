defmodule Pinchflat.YtDlp.CookieCheck do
  @moduledoc """
  Finds out whether YouTube still accepts the cookies in cookies.txt.

  YouTube's home page says whether the visitor is signed in, which takes a second or two. yt-dlp
  isn't needed for it, and the cookies file is only read.
  """

  alias Pinchflat.YtDlp.CookieLink

  @url "https://www.youtube.com/"
  @timeout_ms 20_000
  @domains ["youtube.com", ".youtube.com", "www.youtube.com", ".www.youtube.com"]

  @doc """
  Returns :ok | {:error, :no_cookies | :not_accepted | :no_answer}
  """
  def run do
    case cookie_header() do
      "" -> {:error, :no_cookies}
      header -> ask_youtube(header)
    end
  end

  @doc """
  What to tell the user about a result.

  Returns {:ok, binary()} | {:error, binary()}
  """
  def describe(:ok), do: {:ok, "YouTube accepts these cookies"}
  def describe({:error, :no_cookies}), do: {:error, "There are no YouTube cookies to test yet."}

  def describe({:error, :not_accepted}),
    do: {:error, "YouTube doesn't accept these cookies. Sign out of YouTube and back in, then import them again."}

  def describe({:error, :no_answer}), do: {:error, "YouTube didn't give a clear answer. Try again in a minute."}

  defp ask_youtube(header) do
    with {:ok, page} <- get_page(header),
         [_, signed_in] <- Regex.run(~r/"LOGGED_IN":\s*(true|false)/, page) do
      if signed_in == "true", do: :ok, else: {:error, :not_accepted}
    else
      _ -> {:error, :no_answer}
    end
  end

  # The HTTP client itself would wait forever
  defp get_page(header) do
    task = Task.async(fn -> http_client().get(@url, [{"cookie", header}], body_format: :binary) end)

    case Task.yield(task, @timeout_ms) || Task.shutdown(task, :brutal_kill) do
      {:ok, answer} -> answer
      _ -> {:error, :timeout}
    end
  end

  defp cookie_header do
    case File.read(CookieLink.cookies_path()) do
      {:ok, text} -> text |> String.split(["\r\n", "\n"]) |> Enum.flat_map(&pair/1) |> Enum.join("; ")
      _ -> ""
    end
  end

  # One line is: domain, subdomains too, path, https only, expires, name, value
  defp pair(line) do
    with [domain, _, "/", _, expires, name, value] <-
           line |> String.replace_prefix("#HttpOnly_", "") |> String.split("\t"),
         true <- domain in @domains and not expired?(expires) do
      ["#{name}=#{value}"]
    else
      _ -> []
    end
  end

  # 0 is for cookies that last until the browser closes
  defp expired?(text) do
    case Integer.parse(text) do
      {seconds, _} when seconds > 0 -> seconds < System.os_time(:second)
      _ -> false
    end
  end

  defp http_client, do: Application.get_env(:pinchflat, :http_client, Pinchflat.HTTP.HTTPClient)
end
