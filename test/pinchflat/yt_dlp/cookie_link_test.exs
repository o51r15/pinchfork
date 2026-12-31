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

  @me %{"email" => "me@example.com", "channel" => "@me"}
  @other %{"email" => "other@example.com", "channel" => nil}

  defp payload(cookies, account \\ @me) do
    %{
      "signed_in" => true,
      "version" => "1.0.0",
      "account" => account,
      "confirm" => account["email"],
      "cookies" => cookies
    }
  end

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
    assert %{last_sync_at: nil, account: nil, browser_account: nil} = CookieLink.status()
  end

  describe "the account" do
    defp unasked(cookies, account), do: cookies |> payload(account) |> Map.delete("confirm")

    test "takes nothing in until someone agrees to it", %{path: path, key: key} do
      assert CookieLink.receive(key, unasked([cookie()], @me)) == {:error, :confirm}
      assert File.read!(path) == "before"

      assert %{account: nil, browser_account: "me@example.com · @me", browser_email: "me@example.com"} =
               CookieLink.status()

      # Agreeing to one account is no yes to another
      assert CookieLink.receive(key, %{payload([cookie()], @other) | "confirm" => "me@example.com"}) ==
               {:error, :confirm}

      assert File.read!(path) == "before"

      assert CookieLink.receive(key, payload([cookie()])) == :ok
      assert File.read!(path) =~ "LOGIN_INFO"
      assert %{account: "me@example.com · @me", browser_account: nil} = CookieLink.status()
    end

    test "stays the same when the browser goes to another one", %{path: path, key: key} do
      CookieLink.receive(key, payload([cookie()]))
      kept = File.read!(path)

      assert CookieLink.receive(key, unasked([cookie(%{"value" => "other"})], @other)) == {:error, :other_account}
      assert File.read!(path) == kept
      assert %{account: "me@example.com · @me", browser_account: "other@example.com"} = CookieLink.status()

      # Back again: goes on by itself, also from another channel of the same account
      back = %{"email" => "Me@Example.com", "channel" => "@second"}
      assert CookieLink.receive(key, unasked([cookie(%{"value" => "newer"})], back)) == :ok
      assert File.read!(path) =~ "newer"
      assert %{account: "me@example.com · @second", browser_account: nil} = CookieLink.status()
    end

    test "changes when someone agrees to switch", %{path: path, key: key} do
      CookieLink.receive(key, payload([cookie()]))
      assert CookieLink.receive(key, payload([cookie(%{"value" => "other"})], @other)) == :ok
      assert File.read!(path) =~ "other"
      assert CookieLink.status().account == "other@example.com"
      assert CookieLink.receive(key, unasked([cookie()], @me)) == {:error, :other_account}
    end

    test "has to be known", %{path: path, key: key} do
      CookieLink.receive(key, payload([cookie()]))
      kept = File.read!(path)

      # The last two are what older extensions send
      for account <- [%{}, %{"email" => 1}, %{"email" => nil, "channel" => "@me"}, "text", nil] do
        body = [cookie(%{"value" => "x"})] |> payload() |> Map.merge(%{"account" => account, "confirm" => nil})
        assert CookieLink.receive(key, body) == {:error, :unknown_account}
      end

      assert File.read!(path) == kept
      assert CookieLink.status().account == "me@example.com · @me"
    end

    test "can be asked about without sending the cookies", %{path: path, key: key} do
      CookieLink.receive(key, payload([cookie()]))
      kept = File.read!(path)

      assert CookieLink.receive(key, [] |> unasked(@me) |> Map.delete("cookies")) == :ok
      assert CookieLink.receive(key, [] |> unasked(@other) |> Map.delete("cookies")) == {:error, :other_account}
      assert File.read!(path) == kept
    end

    test "stays with a new download, and goes with a file by hand or unlinking", %{key: key} do
      CookieLink.receive(key, payload([cookie()]))
      key = CookieLink.create_key()
      assert CookieLink.receive(key, unasked([cookie()], @other)) == {:error, :other_account}
      assert CookieLink.receive(key, unasked([cookie()], @me)) == :ok

      CookieLink.forget_account()
      assert CookieLink.receive(key, unasked([cookie()], @me)) == {:error, :confirm}

      CookieLink.receive(key, payload([cookie()]))
      CookieLink.unlink()
      assert CookieLink.receive(CookieLink.create_key(), unasked([cookie()], @me)) == {:error, :confirm}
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
