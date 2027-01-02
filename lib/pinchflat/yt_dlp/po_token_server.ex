defmodule Pinchflat.YtDlp.PoTokenServer do
  @moduledoc """
  Talks to the bgutil PO token provider, which is optional. It's looked for at POT_PROVIDER_URL,
  or as the container `bgutil-provider` from the example compose file.
  With ALL_IN_ONE it runs inside this container, and docker_start sets POT_PROVIDER_URL to it.

  Uses curl rather than :httpc because Erlang's DNS resolver doesn't pick up Docker's embedded
  DNS, while system processes (including curl) do.
  """

  alias Pinchflat.Env
  alias Pinchflat.Platform

  @default_url "http://bgutil-provider:4416"
  @curl_unknown_host 6

  @doc """
  The server's address, without a slash at the end.
  """
  def url do
    url = Env.get("POT_PROVIDER_URL", @default_url)
    url = if url =~ ~r{^https?://}, do: url, else: "http://" <> url

    String.trim_trailing(url, "/")
  end

  @doc """
  Whether the server answers. Without a POT_PROVIDER_URL and with no container by the usual
  name, there simply isn't one.

  Returns :up | :down | :not_set_up
  """
  def status do
    case run_curl(["-s", "-o", Platform.null_device(), "-w", "%{http_code}", "--max-time", "3", url()]) do
      {code, 0} when code != "" -> :up
      {_, @curl_unknown_host} -> if Env.get("POT_PROVIDER_URL"), do: :down, else: :not_set_up
      _ -> :down
    end
  end

  @doc """
  Asks the sidecar to mint a token. An empty JSON body makes bgutil generate its own
  visitor_data and return a real token, so this is an end-to-end test.

  Returns {:ok, token_preview} | {:error, message}
  """
  def fetch_token do
    args = ["-s", "-X", "POST", "-H", "Content-Type: application/json", "-d", "{}", "--max-time", "30"]

    case run_curl(args ++ ["#{url()}/get_pot"]) do
      {output, 0} ->
        case Jason.decode(output) do
          {:ok, %{"poToken" => token}} when is_binary(token) and byte_size(token) > 0 ->
            {:ok, String.slice(token, 0, 40) <> "…"}

          {:ok, resp} ->
            {:error, "Server responded but no token found. Response: #{inspect(resp)}"}

          {:error, _} ->
            {:error, "Server responded but output was not valid JSON: #{String.slice(output, 0, 200)}"}
        end

      {_, @curl_unknown_host} ->
        {:error, "There's no token server at #{url()}."}

      {output, exit_code} ->
        {:error, "Couldn't reach the token server (curl exit #{exit_code}). #{String.slice(output, 0, 200)}"}
    end
  end

  defp run_curl(args) do
    System.cmd("curl", args, stderr_to_stdout: true)
  rescue
    e -> {Exception.message(e), 127}
  end
end
