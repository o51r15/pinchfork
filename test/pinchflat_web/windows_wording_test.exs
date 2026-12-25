defmodule PinchflatWeb.WindowsWordingTest do
  use PinchflatWeb.ConnCase

  import Pinchflat.AccountsFixtures

  @moduletag :windows

  # What people see without Docker shouldn't send them looking for it
  for path <- ~w(/settings/general /settings/downloads /settings/youtube /settings/feeds /setup/storage
                 /system/status /system/backup /system/updates) do
    test "#{path} doesn't mention Docker", %{conn: conn} do
      html = conn |> get(unquote(path)) |> html_response(200)
      # The one place it belongs: for people who move here from it
      html = String.replace(html, "from Pinchfork in Docker", "")

      refute html =~ ~r/docker|compose file|the host\b|inside the container|POT_PROVIDER_URL/i
    end
  end

  @tag :unauthenticated
  test "signing in doesn't mention Docker", %{conn: conn} do
    user_fixture()

    refute conn |> get("/login") |> html_response(200) =~ ~r/docker/i
  end
end
