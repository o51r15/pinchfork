defmodule Pinchflat.YtDlp.CookieLink do
  @moduledoc """
  The link with the browser extension that keeps cookies.txt up to date (Auto import).

  The extension is downloaded from Pinchfork with a key of its own inside. All that key can do is
  replace the YouTube cookies. Only its hash is kept here, and there's one at a time: downloading
  the extension again or unlinking it makes the old one useless.

  The link is locked to one Google account. Many people use a spare account for this, and a browser
  goes back to the everyday one easily. Cookies of an account nobody agreed to are never taken in.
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
  The link as it is now, or nil when there is none.

  - `last_sync_at`: when the extension was last in touch, nil until then
  - `account`: whose cookies are used, like "me@gmail.com · @channel"
  - `browser_account` and `browser_email`: the account the browser is on, when that's another one

  Returns nil | map()
  """
  def status do
    case Settings.record().cookie_link do
      %{"key_hash" => _} = link ->
        %{
          last_sync_at: parse_time(link["last_sync_at"]),
          signed_in: link["signed_in"],
          version: link["version"],
          account: account_text(link["account"]),
          browser_account: account_text(link["browser_account"]),
          browser_email: email(link["browser_account"])
        }

      _ ->
        nil
    end
  end

  @doc """
  Makes a new key for the extension, which replaces any earlier one. The account stays: it's still
  the one the cookies are from.

  Returns binary()
  """
  def create_key do
    key = 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
    account = (Settings.record().cookie_link || %{})["account"]
    save(%{"key_hash" => hash(key), "account" => account})

    key
  end

  @doc """
  Forgets the extension. The cookies it sent stay.
  """
  def unlink, do: save(nil)

  @doc """
  For when cookies.txt is replaced or removed by hand: they're no longer the extension's account's,
  so it has to ask before it replaces them.
  """
  def forget_account do
    case Settings.record().cookie_link do
      %{"account" => %{}} = link -> link |> Map.put("account", nil) |> save()
      _ -> :ok
    end
  end

  @doc """
  Takes in what the extension sent.

  It first says which account the browser is on, without the cookies. It only sends them when the
  answer is :ok. `confirm` holds the email of the account the user has just agreed to. Being signed
  out is worth knowing, but doesn't replace cookies that may still work.

  Returns :ok | {:error, :unauthorized | :invalid | :unknown_account | :confirm | :other_account}
  """
  def receive(key, payload) do
    link = Settings.record().cookie_link

    cond do
      not valid_key?(link, key) -> {:error, :unauthorized}
      payload["signed_in"] == false -> record(link, payload, %{"signed_in" => false, "browser_account" => nil})
      true -> receive_from(link, payload, clean_account(payload["account"]))
    end
  end

  defp receive_from(link, payload, nil) do
    record(link, payload, %{"signed_in" => true, "browser_account" => nil})
    {:error, :unknown_account}
  end

  defp receive_from(link, payload, account) do
    locked = email(link["account"])

    cond do
      account["email"] in [locked, normalize(payload["confirm"])] ->
        take_in(link, payload, account)

      locked ->
        record(link, payload, %{"signed_in" => true, "browser_account" => account})
        {:error, :other_account}

      true ->
        record(link, payload, %{"signed_in" => true, "browser_account" => account})
        {:error, :confirm}
    end
  end

  # Without cookies it's only the question whether they may be sent
  defp take_in(_link, payload, _account) when not is_map_key(payload, "cookies"), do: :ok

  defp take_in(link, payload, account) do
    with {:ok, cookies} <- check_cookies(payload["cookies"]) do
      write!(cookies)
      record(link, payload, %{"signed_in" => true, "account" => account, "browser_account" => nil})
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

  # The email is what tells accounts apart. One account can have several channels.
  defp clean_account(%{"email" => email} = account) do
    case normalize(email) do
      nil -> nil
      email -> %{"email" => email, "channel" => channel(account["channel"])}
    end
  end

  defp clean_account(_), do: nil

  defp normalize(email) when is_binary(email) do
    email = email |> String.trim() |> String.downcase() |> String.slice(0, 200)
    if email =~ "@", do: email
  end

  defp normalize(_), do: nil

  defp channel(name) when is_binary(name) and name != "", do: String.slice(name, 0, 200)
  defp channel(_), do: nil

  defp email(%{"email" => email}), do: email
  defp email(_), do: nil

  defp account_text(%{"email" => email, "channel" => channel}),
    do: Enum.join(Enum.filter([email, channel], & &1), " · ")

  defp account_text(_), do: nil

  defp record(link, payload, changes) do
    link
    |> Map.merge(%{
      "last_sync_at" => DateTime.to_iso8601(DateTime.utc_now()),
      "version" => payload["version"] |> to_string() |> String.slice(0, 20)
    })
    |> Map.merge(changes)
    |> save()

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
