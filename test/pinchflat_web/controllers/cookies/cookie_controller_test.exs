defmodule PinchflatWeb.Cookies.CookieControllerTest do
  use PinchflatWeb.ConnCase

  alias Pinchflat.YtDlp.CookieLink
  alias Pinchflat.YtDlp.CookieExtension
  alias PinchflatWeb.Cookies.CookieController

  @address "http://192.168.1.5:8946"

  setup do
    # Another test may have left one
    File.mkdir_p!(Path.dirname(CookieLink.cookies_path()))
    File.write!(CookieLink.cookies_path(), "")
    on_exit(fn -> File.rm(CookieLink.cookies_path()) end)
  end

  defp unzip(conn) do
    {:ok, files} = conn |> response(200) |> :zip.unzip([:memory])
    Map.new(files, fn {name, contents} -> {to_string(name), contents} end)
  end

  defp download(conn, address \\ @address),
    do: get(conn, ~p"/settings/youtube/extension?#{[for: CookieController.sign_address(address)]}")

  describe "downloading the extension" do
    test "gives one that only reaches YouTube and this Pinchfork, with a working key", %{conn: conn} do
      files = conn |> download() |> unzip()

      manifest = Jason.decode!(files["pinchfork-cookies/manifest.json"])
      assert manifest["host_permissions"] == ["https://*.youtube.com/*", "http://192.168.1.5/*"]
      assert [%{"matches" => ["http://192.168.1.5/*"], "js" => ["page.js"]}] = manifest["content_scripts"]

      for file <- ~w(background.js page.js popup.html popup.js icon.png) do
        assert byte_size(files["pinchfork-cookies/#{file}"]) > 0
      end

      assert %{"address" => @address, "key" => key} = Jason.decode!(files["pinchfork-cookies/config.json"])
      assert CookieLink.receive(key, %{"signed_in" => false}) == :ok
    end

    test "needs a link from our own page, and leaves the key alone otherwise", %{conn: conn} do
      key = CookieLink.create_key()

      for path <- [~p"/settings/youtube/extension", ~p"/settings/youtube/extension?for=http://evil.test"] do
        assert conn |> get(path) |> redirected_to() == ~p"/settings/youtube"
      end

      assert CookieLink.receive(key, %{"signed_in" => false}) == :ok
    end

    @tag :unauthenticated
    test "needs someone who's signed in", %{conn: conn} do
      assert conn |> download() |> redirected_to() =~ ~r"/(login|setup)"
    end
  end

  describe "receiving cookies" do
    @describetag :unauthenticated

    defp send_cookies(conn, key, body) do
      conn
      |> put_req_header("content-type", "application/json")
      |> put_req_header("authorization", "Bearer #{key}")
      |> post(~p"/api/cookies", Jason.encode!(body))
    end

    test "works with the key, without being signed in to Pinchfork", %{conn: conn} do
      cookie = %{domain: ".youtube.com", path: "/", name: "LOGIN_INFO", value: "x", secure: true, expires: 1}
      body = %{signed_in: true, version: "1.0.0", account: %{email: "me@example.com"}, cookies: [cookie]}
      key = CookieLink.create_key()

      assert %{"error" => "confirm"} = conn |> send_cookies(key, body) |> json_response(409)
      assert File.read!(CookieLink.cookies_path()) == ""

      answer = conn |> send_cookies(key, Map.put(body, :confirm, "me@example.com")) |> json_response(200)
      assert answer == %{"ok" => true, "version" => CookieExtension.version(), "account" => "me@example.com"}

      other = put_in(body.account.email, "other@example.com")

      assert %{"error" => "other_account", "account" => "me@example.com"} =
               conn |> send_cookies(key, other) |> json_response(409)

      assert File.read!(CookieLink.cookies_path()) =~ "LOGIN_INFO\tx"
    end

    test "says no to a wrong key, no key, and useless cookies", %{conn: conn} do
      key = CookieLink.create_key()

      assert conn |> send_cookies("nope", %{signed_in: false}) |> json_response(401)
      assert conn |> post(~p"/api/cookies", %{}) |> json_response(401)

      assert conn
             |> send_cookies(key, %{signed_in: true, cookies: [], account: %{email: "a@b.c"}, confirm: "a@b.c"})
             |> json_response(422)
    end
  end

  describe "testing the cookies from the extension" do
    @describetag :unauthenticated

    defp test_cookies(conn, key),
      do: conn |> put_req_header("authorization", "Bearer #{key}") |> post(~p"/api/cookies/test")

    test "says whether YouTube accepts them", %{conn: conn} do
      key = CookieLink.create_key()
      File.write!(CookieLink.cookies_path(), ".youtube.com\tTRUE\t/\tTRUE\t0\tLOGIN_INFO\tx\n")

      expect(HTTPClientMock, :get, 2, fn _url, _headers, _opts -> {:ok, ~s("LOGGED_IN":true)} end)
      assert %{"works" => true, "text" => "YouTube accepts" <> _} = conn |> test_cookies(key) |> json_response(200)

      expect(HTTPClientMock, :get, fn _url, _headers, _opts -> {:ok, ~s("LOGGED_IN":false)} end)
      assert %{"works" => false} = conn |> test_cookies(key) |> json_response(200)
    end

    test "needs the key, and doesn't ask YouTube without it", %{conn: conn} do
      CookieLink.create_key()
      assert conn |> test_cookies("nope") |> json_response(401)
      assert conn |> post(~p"/api/cookies/test") |> json_response(401)
    end
  end

  test "cookies and keys stay out of the log" do
    filtered = Phoenix.Logger.filter_values(%{"cookies" => [%{"value" => "x"}], "youtube_api_key" => "y", "url" => "z"})
    assert filtered == %{"cookies" => "[FILTERED]", "youtube_api_key" => "[FILTERED]", "url" => "z"}
  end
end
