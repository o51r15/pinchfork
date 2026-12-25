defmodule Pinchflat.Lifecycle.UserScripts.WindowsCommandRunnerTest do
  use Pinchflat.DataCase

  alias Pinchflat.Utils.FilesystemUtils
  alias Pinchflat.Lifecycle.UserScripts.CommandRunner, as: Runner

  @moduletag :windows

  @tricky %{title: ~S|"&echo hacked>pwned.txt& %PATH% ^ 🎬 日本語|}

  setup do
    folder = Path.join(Application.get_env(:pinchflat, :extras_directory), "user-scripts")
    File.rm_rf!(folder)
    on_exit(fn -> File.rm_rf!(folder) end)

    {:ok, folder: folder, tmp_dir: Application.get_env(:pinchflat, :tmpfile_directory)}
  end

  test "a PowerShell script gets the event and a file with the data", %{folder: folder, tmp_dir: tmp_dir} do
    FilesystemUtils.write_p!(Path.join(folder, "lifecycle.ps1"), """
    param($Event, $DataFile)
    $data = Get-Content -Raw -Encoding UTF8 $DataFile | ConvertFrom-Json
    [IO.File]::WriteAllText("#{tmp_dir}/result", "$Event|$($data.title)")
    exit 3
    """)

    assert {:ok, _output, 3} = Runner.run(:media_downloaded, @tricky)
    assert File.read!(Path.join(tmp_dir, "result")) == "media_downloaded|" <> @tricky.title
  end

  test "so does a batch file, and nothing in the data is run", %{folder: folder, tmp_dir: tmp_dir} do
    FilesystemUtils.write_p!(
      Path.join(folder, "lifecycle.bat"),
      "@echo off\r\necho %1\r\ncopy /y %2 \"#{String.replace(tmp_dir, "/", "\\")}\\copy.json\" >nul\r\nexit /b 0\r\n"
    )

    assert {:ok, output, 0} = Runner.run(:media_deleted, @tricky)
    assert output =~ "media_deleted"
    assert tmp_dir |> Path.join("copy.json") |> File.read!() |> Jason.decode!() == %{"title" => @tricky.title}
    refute File.exists?(Path.join(tmp_dir, "pwned.txt"))
  end

  test "data that's too long for a command line arrives", %{folder: folder, tmp_dir: tmp_dir} do
    FilesystemUtils.write_p!(
      Path.join(folder, "lifecycle.ps1"),
      "[IO.File]::WriteAllText('#{tmp_dir}/result', (Get-Item $args[1]).Length)"
    )

    assert {:ok, _output, 0} = Runner.run(:media_downloaded, %{description: String.duplicate("x", 100_000)})
    assert "#{tmp_dir}/result" |> File.read!() |> String.to_integer() > 100_000
  end

  test "the file with the data is gone afterwards", %{folder: folder} do
    FilesystemUtils.write_p!(Path.join(folder, "lifecycle.ps1"), "Write-Output $args[1]")

    assert {:ok, output, 0} = Runner.run(:media_downloaded, @tricky)
    refute File.exists?(String.trim(output))
  end

  test "an empty script or none at all is skipped", %{folder: folder} do
    assert {:ok, :no_executable} = Runner.run(:media_downloaded, %{})

    FilesystemUtils.write_p!(Path.join(folder, "lifecycle.ps1"), "")
    assert {:ok, :no_executable} = Runner.run(:media_downloaded, %{})
  end
end
