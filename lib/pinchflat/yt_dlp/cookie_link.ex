defmodule Pinchflat.YtDlp.CookieLink do
  @moduledoc """
  The link with the browser extension that keeps cookies.txt up to date (Auto import).

  The extension is downloaded from Pinchfork with a key of its own inside. All that key can do is
  replace the YouTube cookies. Only its hash is kept here, and there's one at a time: downloading
  the extension again or unlinking it makes the old one useless.
  """

  alias Pinchflat.Repo
  alias Pinchflat.Settings
  alias Pinchflat.Utils.FilesystemUtils

  @topic "cookie_link"
  # Only there while someone is signed in to YouTube
  @sign_in_cookie "LOGIN_INFO"
  @max_cookies 500

  @doc """
  Where cookies.txt is. yt-dlp both reads and writes it.
  """
  def cookies_path, do: Path.join(Application.get_env(:pinchflat, :extras_directory), "cookies.txt")

  @doc """
  Hears `:cookie_link_changed` whenever the extension has sent something.
  """
  def subscribe, do: Phoenix.PubSub.subscribe(Pinchflat.PubSub, @topic)

  @doc """
  The link as it is now.

  Returns nil | %{last_sync_at: DateTime.t() | nil, signed_in: boolean() | nil, version: binary() | nil, account: binary() | nil}.
  `last_sync_at` is nil until the extension has been in touch.
  """
  def status do
    case Settings.record().cookie_link do
      %{"key_hash" => _} = link ->
        %{
          last_sync_at: parse_time(link["last_sync_at"]),
          signed_in: link["signed_in"],
          version: link["version"],
          account: link["account"]
        }

      _ ->
        nil
    end
  end

  @doc """
  Makes a new key for the extension, which replaces any earlier one.

  Returns binary()
  """
  def create_key do
    key = 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
    save(%{"key_hash" => hash(key)})

    key
  end

  @doc """
  Forgets the extension. The cookies it sent stay.
  """
  def unlink, do: save(nil)

  @doc """
  For when cookies.txt is replaced or removed by hand: they're no longer the extension's account's.
  """
  def forget_account do
    case Settings.record().cookie_link do
      %{"account" => _} = link -> link |> Map.delete("account") |> save()
      _ -> :ok
    end
  end

  @doc """
  Takes in what the extension sent. Being signed out is worth knowing, but doesn't replace cookies
  that may still work.

  Returns :ok | {:error, :unauthorized | :invalid}
  """
  def receive(key, payload) do
    link = Settings.record().cookie_link

    cond do
      not valid_key?(link, key) ->
        {:error, :unauthorized}

      payload["signed_in"] == false ->
        record(link, payload, false)

      true ->
        with {:ok, cookies} <- check_cookies(payload["cookies"]) do
          write!(cookies)
          # When signed out, the cookies here are still the last account's
          link |> Map.put("account", account(payload["account"])) |> record(payload, true)
        end
    end
  end

  @doc """
  Whether this is the linked extension's key.
  """
  def linked?(key), do: valid_key?(Settings.record().cookie_link, key)

  defp valid_key?(%{"key_hash" => key_hash}, key) when is_binary(key),
    do: Plug.Crypto.secure_compare(key_hash, hash(key))

  defp valid_key?(_link, _key), do: false

  defp hash(key), do: :sha256 |> :crypto.hash(key) |> Base.encode16(case: :lower)

  # "name@gmail.com · @channel", as far as the extension could find out
  defp account(%{} = account) do
    [account["email"], account["channel"]]
    |> Enum.filter(&(is_binary(&1) and &1 != ""))
    |> Enum.map_join(" · ", &String.slice(&1, 0, 200))
    |> case do
      "" -> nil
      text -> text
    end
  end

  defp account(_), do: nil

  defp record(link, payload, signed_in) do
    save(
      Map.merge(link, %{
        "last_sync_at" => DateTime.to_iso8601(DateTime.utc_now()),
        "signed_in" => signed_in,
        "version" => payload["version"] |> to_string() |> String.slice(0, 20)
      })
    )

    :ok
  end

  defp save(link) do
    Settings.record() |> Ecto.Changeset.change(cookie_link: link) |> Repo.update!()
    Phoenix.PubSub.broadcast(Pinchflat.PubSub, @topic, :cookie_link_changed)
  end

  defp check_cookies(cookies) when is_list(cookies) and length(cookies) <= @max_cookies do
    cookies = Enum.filter(cookies, &youtube_cookie?/1)

    if Enum.any?(cookies, &(&1["name"] == @sign_in_cookie)), do: {:ok, cookies}, else: {:error, :invalid}
  end

  defp check_cookies(_cookies), do: {:error, :invalid}

  # A tab or a line break would become an extra field or line in the file
  defp youtube_cookie?(%{"domain" => domain, "path" => path, "name" => name, "value" => value})
       when is_binary(domain) and is_binary(path) and is_binary(name) and is_binary(value) do
    String.trim_leading(domain, ".") =~ ~r/\A([a-z0-9-]+\.)*youtube\.com\z/ and name != "" and
      not Enum.any?([path, name, value], &(&1 =~ ~r/[[:cntrl:]]/))
  end

  defp youtube_cookie?(_cookie), do: false

  # The Netscape format. Through a temporary file, so yt-dlp never reads half of it.
  defp write!(cookies) do
    path = cookies_path()
    temp_path = path <> ".new"
    lines = Enum.map(cookies, &[line(&1), "\n"])

    FilesystemUtils.write_p!(temp_path, "")
    # It's as good as a password
    File.chmod(temp_path, 0o600)

    File.write!(temp_path, [
      "# Netscape HTTP Cookie File\n# Kept up to date by the Pinchfork browser extension\n\n" | lines
    ])

    File.rename!(temp_path, path)
  end

  defp line(cookie) do
    http_only = if cookie["httpOnly"] == true, do: "#HttpOnly_", else: ""

    Enum.join(
      [
        http_only <> cookie["domain"],
        flag(String.starts_with?(cookie["domain"], ".")),
        cookie["path"],
        flag(cookie["secure"] == true),
        expires(cookie["expires"]),
        cookie["name"],
        cookie["value"]
      ],
      "\t"
    )
  end

  defp flag(true), do: "TRUE"
  defp flag(false), do: "FALSE"

  # 0 is for cookies that last until the browser closes
  defp expires(seconds) when is_number(seconds) and seconds > 0, do: trunc(seconds)
  defp expires(_), do: 0

  defp parse_time(nil), do: nil

  defp parse_time(text) do
    case DateTime.from_iso8601(text) do
      {:ok, time, _} -> time
      _ -> nil
    end
  end
end
