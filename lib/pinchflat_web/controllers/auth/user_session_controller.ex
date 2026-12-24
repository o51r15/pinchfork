defmodule PinchflatWeb.Auth.UserSessionController do
  use PinchflatWeb, :controller

  alias Pinchflat.Accounts
  alias Pinchflat.Accounts.LoginThrottle
  alias PinchflatWeb.UserAuth

  plug :put_layout, html: {PinchflatWeb.Layouts, :auth}

  def new(conn, _params) do
    if Accounts.any_users?() do
      render(conn, :new, page_title: "Sign in", username: nil, error: nil)
    else
      redirect(conn, to: ~p"/setup")
    end
  end

  def create(conn, %{"user" => %{"username" => username, "password" => password} = user_params}) do
    throttle_key = client_ip(conn)

    cond do
      LoginThrottle.blocked?(throttle_key) ->
        conn
        |> put_status(:too_many_requests)
        |> render(:new,
          page_title: "Sign in",
          username: username,
          error: "Too many failed attempts. Wait 15 minutes and try again."
        )

      user = Accounts.get_user_by_username_and_password(username, password) ->
        LoginThrottle.reset(throttle_key)
        UserAuth.log_in_user(conn, user, user_params)

      true ->
        LoginThrottle.record_failure(throttle_key)

        conn
        |> put_status(:unauthorized)
        |> render(:new, page_title: "Sign in", username: username, error: "That username and password don't match.")
    end
  end

  def create(conn, _params), do: redirect(conn, to: ~p"/login")

  def delete(conn, _params) do
    conn
    |> put_flash(:info, "You've been signed out.")
    |> UserAuth.log_out_user()
  end

  # Behind a reverse proxy every visitor arrives from the proxy's address, so one person's
  # mistakes would lock everyone out. The proxy adds the real address to the end of this header.
  # It's only believed from a private address, where a proxy sits; anyone else could make it up.
  defp client_ip(conn) do
    forwarded = conn |> get_req_header("x-forwarded-for") |> List.last("") |> String.split(",") |> List.last()

    with true <- private?(conn.remote_ip),
         {:ok, address} <- forwarded |> String.trim() |> String.to_charlist() |> :inet.parse_address() do
      address |> :inet.ntoa() |> to_string()
    else
      _ -> conn.remote_ip |> :inet.ntoa() |> to_string()
    end
  end

  defp private?({127, _, _, _}), do: true
  defp private?({10, _, _, _}), do: true
  defp private?({192, 168, _, _}), do: true
  defp private?({172, second, _, _}), do: second in 16..31
  defp private?({0, 0, 0, 0, 0, 0xFFFF, a, b}), do: private?({div(a, 256), rem(a, 256), div(b, 256), rem(b, 256)})
  defp private?({0, 0, 0, 0, 0, 0, 0, 1}), do: true
  defp private?({first, _, _, _, _, _, _, _}), do: first in 0xFC00..0xFDFF
  defp private?(_address), do: false
end
