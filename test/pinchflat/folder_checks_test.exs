defmodule Pinchflat.FolderChecksTest do
  use ExUnit.Case, async: false

  alias Pinchflat.Health

  defp check(opts, key), do: opts |> Health.folder_checks() |> Enum.find(&(&1.key == key))

  test "folders that can be written to are fine" do
    assert Enum.all?(Health.folder_checks(), &(&1.state == :ok and &1.advice == nil))
  end

  test "a downloads folder inside the container is a problem, a backups folder a warning" do
    opts = [outside_container?: fn _ -> false end]

    downloads = check(opts, :downloads)
    assert downloads.state == :bad
    assert downloads.result == "Not connected to a folder"
    assert downloads.advice =~ "lost the next time Pinchfork is updated"

    assert check(opts, :backups).state == :warn
  end

  test "a folder that can't be written to says so in plain words" do
    media_directory = Application.get_env(:pinchflat, :media_directory)
    on_exit(fn -> Application.put_env(:pinchflat, :media_directory, media_directory) end)
    # A file, so there can't be a folder in it
    Application.put_env(:pinchflat, :media_directory, Path.join(Path.absname("mix.exs"), "nope"))

    downloads = check([], :downloads)
    assert downloads.state == :bad
    assert downloads.result == "Can't write to it"
    assert downloads.advice =~ if(Pinchflat.Platform.windows?(), do: "installer", else: "permissions")
  end
end
