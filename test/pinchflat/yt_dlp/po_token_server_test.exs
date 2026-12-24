defmodule Pinchflat.YtDlp.PoTokenServerTest do
  use ExUnit.Case, async: false

  alias Pinchflat.YtDlp.PoTokenServer

  setup do
    on_exit(fn -> System.delete_env("POT_PROVIDER_URL") end)
  end

  test "looks for the container from the example compose file unless told otherwise" do
    assert PoTokenServer.url() == "http://bgutil-provider:4416"

    System.put_env("POT_PROVIDER_URL", " 192.168.1.5:4416/ ")
    assert PoTokenServer.url() == "http://192.168.1.5:4416"
  end

  test "having none is fine, having set one that doesn't answer isn't" do
    assert PoTokenServer.status() == :not_set_up
    assert {:error, "There's no token server at" <> _} = PoTokenServer.fetch_token()

    System.put_env("POT_PROVIDER_URL", "http://127.0.0.1:1")
    assert PoTokenServer.status() == :down
  end
end
