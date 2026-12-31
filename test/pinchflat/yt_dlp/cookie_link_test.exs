defmodule Pinchflat.YtDlp.CookieLinkTest do
  use Pinchflat.DataCase

  alias Pinchflat.Settings
  alias Pinchflat.YtDlp.CookieLink

  setup do
    path = CookieLink.cookies_path()
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, "before")
    on_exit(fn -> File.rm(path) end)

    %{path: path, key: CookieLink.create_key()}
  end

  defp cookie(attrs \\ %{}) do
    Map.merge(
      %{
        "domain" => ".youtube.com",
        "path" => "/",
        "secure" => true,
        "httpOnly" => true,
        "expires" => 1_830_000_000.55,
        "name" => "LOGIN_INFO",
        "value" => "abc=="
      },
      attrs
    )
  end

  defp payload(cookies), do: %{"signed_in" => true, "version" => "1.0.0", "cookies" => cookies}

  test "writes the cookies the way yt-dlp reads them", %{path: path, key: key} do
    cookies = [
      cookie(),
      cookie(%{
        "domain" => "www.youtube.com",
        "httpOnly" => false,
        "secure" => false,
        "expires" => 0,
        "name" => "PREF",
        "value" => ""
      })
    ]

    assert CookieLink.receive(key, payload(cookies)) == :ok

    assert "# Netscape HTTP Cookie File\n" <> rest = File.read!(path)
    assert rest =~ "\n#HttpOnly_.youtube.com\tTRUE\t/\tTRUE\t1830000000\tLOGIN_INFO\tabc==\n"
    assert rest =~ "\nwww.youtube.com\tFALSE\t/\tFALSE\t0\tPREF\t\n"
    assert %{signed_in: true, version: "1.0.0", last_sync_at: %DateTime{}} = CookieLink.status()
    refute File.exists?(path <> ".new")
  end

  test "keeps the key itself out of the database", %{key: key} do
    refute inspect(Settings.record().cookie_link) =~ key
    assert CookieLink.status() == %{last_sync_at: nil, signed_in: nil, version: nil, account: nil}
  end

  test "remembers whose cookies they are, for as long as they're kept", %{key: key} do
    from = fn account -> [cookie()] |> payload() |> Map.put("account", account) end

    CookieLink.receive(key, from.(%{"email" => "me@example.com", "channel" => "@me"}))
    assert CookieLink.status().account == "me@example.com · @me"

    CookieLink.receive(key, %{"signed_in" => false, "account" => nil})
    assert CookieLink.status().account == "me@example.com · @me"

    CookieLink.receive(key, from.(%{"email" => nil, "channel" => "@other"}))
    assert CookieLink.status().account == "@other"

    # Someone else's cookies must never be shown under the last name
    for unknown <- [nil, %{}, %{"email" => 1}, "text"] do
      CookieLink.receive(key, from.(unknown))
      assert CookieLink.status().account == nil
    end
  end

  test "only takes the current key", %{path: path, key: old_key} do
    assert CookieLink.receive("wrong", payload([cookie()])) == {:error, :unauthorized}
    assert CookieLink.receive(nil, payload([cookie()])) == {:error, :unauthorized}

    new_key = CookieLink.create_key()
    assert CookieLink.receive(old_key, payload([cookie()])) == {:error, :unauthorized}

    CookieLink.unlink()
    assert CookieLink.receive(new_key, payload([cookie()])) == {:error, :unauthorized}
    assert CookieLink.status() == nil
    assert File.read!(path) == "before"
  end

  test "being signed out doesn't replace the cookies", %{path: path, key: key} do
    assert CookieLink.receive(key, %{"signed_in" => false, "version" => "1.0.0", "cookies" => []}) == :ok
    assert File.read!(path) == "before"
    assert CookieLink.status().signed_in == false
  end

  test "refuses what isn't a signed-in set of YouTube cookies", %{path: path, key: key} do
    for cookies <- [
          nil,
          [],
          "text",
          ["text"],
          [cookie(%{"name" => "PREF"})],
          [cookie(%{"domain" => ".notyoutube.com"})],
          [cookie(%{"domain" => "youtube.com.evil.test"})],
          List.duplicate(cookie(), 501)
        ] do
      assert CookieLink.receive(key, payload(cookies)) == {:error, :invalid}
    end

    assert File.read!(path) == "before"
  end

  test "leaves out cookies that would add lines or fields to the file", %{path: path, key: key} do
    cookies = [
      cookie(),
      cookie(%{"name" => "A", "value" => "x\n.google.com\tTRUE"}),
      cookie(%{"name" => "B\tC"}),
      cookie(%{"name" => "D", "path" => "/\r\n"}),
      cookie(%{"name" => "E", "domain" => ".google.com"})
    ]

    assert CookieLink.receive(key, payload(cookies)) == :ok
    assert path |> File.read!() |> String.split("\n") |> Enum.count(&(&1 =~ "\t")) == 1
  end
end
