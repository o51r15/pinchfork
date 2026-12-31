defmodule Pinchflat.YtDlp.CookieCheckTest do
  use Pinchflat.DataCase

  alias Pinchflat.YtDlp.CookieCheck
  alias Pinchflat.YtDlp.CookieLink

  setup do
    path = CookieLink.cookies_path()
    File.mkdir_p!(Path.dirname(path))
    # Another test may have left one
    File.rm(path)
    on_exit(fn -> File.rm(path) end)

    %{path: path}
  end

  @file_text Enum.join(
               [
                 "# Netscape HTTP Cookie File",
                 "",
                 "#HttpOnly_.youtube.com\tTRUE\t/\tTRUE\t4000000000\tLOGIN_INFO\tabc==",
                 ".youtube.com\tTRUE\t/\tFALSE\t0\tPREF\ta=b",
                 ".youtube.com\tTRUE\t/\tTRUE\t1000\tOLD\texpired",
                 ".google.com\tTRUE\t/\tTRUE\t4000000000\tSID\tnot-for-youtube",
                 "music.youtube.com\tFALSE\t/\tTRUE\t4000000000\tMUSIC\tother-site"
               ],
               "\r\n"
             )

  test "asks YouTube with the cookies meant for it", %{path: path} do
    File.write!(path, @file_text)

    expect(HTTPClientMock, :get, 2, fn url, [{"cookie", cookies}], _opts ->
      assert cookies == "LOGIN_INFO=abc==; PREF=a=b"

      case url do
        "https://www.youtube.com/" -> {:ok, ~s|ytcfg.set({"LOGGED_IN":true,"X":1})|}
        "https://www.youtube.com/getAccountSwitcherEndpoint" -> {:ok, ")]}'\n" <> Jason.encode!(accounts())}
      end
    end)

    assert CookieCheck.run() == {:ok, "used@example.com"}

    assert CookieCheck.describe({:ok, "used@example.com"}) ==
             {:ok, "YouTube accepts these cookies, from used@example.com"}

    # yt-dlp is the only one that writes it
    assert File.read!(path) == @file_text
  end

  # The way YouTube lists them: every account with its channels, one of which is in use
  defp accounts do
    section = fn email, selected ->
      %{
        accountSectionListRenderer: %{
          contents: [
            %{accountItemSectionRenderer: %{contents: Enum.map(selected, &%{accountItem: %{isSelected: &1}})}}
          ],
          header: %{googleAccountHeaderRenderer: %{email: %{simpleText: email}}}
        }
      }
    end

    %{
      data: %{
        actions: [%{sections: [section.("first@example.com", [false]), section.("used@example.com", [false, true])]}]
      }
    }
  end

  test "works without knowing whose they are", %{path: path} do
    File.write!(path, @file_text)

    for answer <- [{:ok, "<html>"}, {:ok, "{}"}, {:error, "HTTP request failed"}] do
      expect(HTTPClientMock, :get, fn _url, _headers, _opts -> {:ok, ~s("LOGGED_IN":true)} end)
      expect(HTTPClientMock, :get, fn _url, _headers, _opts -> answer end)
      assert CookieCheck.run() == {:ok, nil}
    end
  end

  test "tells cookies YouTube refuses from no answer", %{path: path} do
    File.write!(path, @file_text)

    for {answer, result} <- [
          {{:ok, ~s("LOGGED_IN":false)}, {:error, :not_accepted}},
          {{:ok, "a consent page"}, {:error, :no_answer}},
          {{:error, "HTTP request failed with status code 429: Too Many Requests"}, {:error, :no_answer}}
        ] do
      expect(HTTPClientMock, :get, fn _url, _headers, _opts -> answer end)
      assert CookieCheck.run() == result
      assert {:error, _text} = CookieCheck.describe(result)
    end
  end

  test "doesn't ask without cookies", %{path: path} do
    assert CookieCheck.run() == {:error, :no_cookies}
    File.write!(path, "# Netscape HTTP Cookie File\n")
    assert CookieCheck.run() == {:error, :no_cookies}
  end
end
