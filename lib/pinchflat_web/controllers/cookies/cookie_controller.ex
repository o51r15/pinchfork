defmodule PinchflatWeb.Cookies.CookieController do
  use PinchflatWeb, :controller

  alias Pinchflat.YtDlp.CookieLink
  alias Pinchflat.YtDlp.CookieCheck
  alias Pinchflat.YtDlp.CookieExtension

  @salt "cookie extension address"
  @link_max_age_seconds 24 * 60 * 60

  @doc """
  The download link's proof that it's from our own page. Downloading replaces the key and puts the
  address in the extension, so another site mustn't be able to make this link.
  """
  def sign_address(address), do: Phoenix.Token.sign(PinchflatWeb.Endpoint, @salt, address)

  def download_extension(conn, %{"for" => signed}) do
    with {:ok, address} <- Phoenix.Token.verify(PinchflatWeb.Endpoint, @salt, signed, max_age: @link_max_age_seconds),
         {:ok, zip} <- CookieExtension.build_zip(address, CookieLink.create_key()) do
      conn
      |> put_resp_header("cache-control", "no-store")
      |> send_download({:binary, zip}, filename: "pinchfork-cookies.zip")
    else
      _ -> try_again(conn)
    end
  end

  def download_extension(conn, _params), do: try_again(conn)

  @doc """
  Where the extension asks whether it may send this account's cookies, and then sends them. It isn't signed in to Pinchfork; its key is checked instead.
  """
  def update(conn, params) do
    case CookieLink.receive(key(conn), params) do
      :ok ->
        json(conn, answer(%{ok: true}))

      {:error, :unauthorized} ->
        conn |> put_status(:unauthorized) |> json(%{error: "unlinked"})

      {:error, reason} when reason in [:confirm, :other_account] ->
        conn |> put_status(:conflict) |> json(answer(%{error: reason}))

      {:error, reason} ->
        conn |> put_status(:unprocessable_entity) |> json(answer(%{error: reason}))
    end
  end

  # `account` is whose cookies Pinchfork uses
  defp answer(map), do: Map.merge(map, %{version: CookieExtension.version(), account: CookieLink.status().account})

  @doc """
  The extension's Test button: asks YouTube whether the cookies Pinchfork has still work.
  """
  def test(conn, _params) do
    if CookieLink.linked?(key(conn)) do
      {result, text} = CookieCheck.describe(CookieCheck.run())
      json(conn, %{works: result == :ok, text: text})
    else
      conn |> put_status(:unauthorized) |> json(%{error: "unlinked"})
    end
  end

  defp key(conn) do
    case get_req_header(conn, "authorization") do
      ["Bearer " <> key] -> key
      _ -> nil
    end
  end

  defp try_again(conn) do
    conn
    |> put_flash(:error, "That download link has expired. Try it again.")
    |> redirect(to: ~p"/settings/youtube")
  end
end
