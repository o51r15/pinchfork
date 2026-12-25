defmodule Pinchflat.TestingHelperMethods do
  @moduledoc false

  use ExUnit.CaseTemplate

  def now do
    DateTime.utc_now()
  end

  def now_plus(offset, unit) when unit in [:minute, :minutes] do
    DateTime.add(now(), offset, :minute)
  end

  def now_minus(offset, unit) when unit in [:minute, :minutes] do
    DateTime.add(now(), -offset, :minute)
  end

  def now_minus(offset, unit) when unit in [:day, :days] do
    DateTime.add(now(), -offset, :day)
  end

  def assert_changed(checker_fun, action_fn) do
    before_res = checker_fun.()
    action_fn.()
    after_res = checker_fun.()

    assert before_res != after_res
  end

  def assert_changed([from: from, to: to], checker_fun, action_fn) do
    before_res = checker_fun.()
    action_fn.()
    after_res = checker_fun.()

    assert before_res == from
    assert after_res == to
  end

  def render_metadata(metadata_name) do
    json_filepath =
      Path.join([
        File.cwd!(),
        "test",
        "support",
        "files",
        "#{metadata_name}.json"
      ])

    # The fixtures were recorded in the dev container, where the project lives in /app
    json_filepath
    |> File.read!()
    |> String.replace("/app/test/", Path.absname("test") <> "/")
    |> String.replace(~s("/tmp/), ~s("#{tmp_dir()}/))
  end

  def render_parsed_metadata(metadata_name) do
    metadata_name
    |> render_metadata()
    |> Phoenix.json_library().decode!()
  end

  @doc """
  The path of a stand-in for a real program: a script in test/support/scripts/yt-dlp-mocks. On
  Windows it's an .exe of the same name, see tooling/windows/build.ps1.
  """
  def mock_executable(name) do
    extension = if match?({:win32, _}, :os.type()), do: ".exe", else: ".sh"

    Path.absname("test/support/scripts/yt-dlp-mocks/" <> name <> extension)
  end

  # With forward slashes, like every path in the app
  def tmp_dir, do: Pinchflat.Platform.normalize_path(System.tmp_dir!())

  def media_directory, do: Application.get_env(:pinchflat, :media_directory)

  def create_platform_directories do
    File.mkdir_p!(Application.get_env(:pinchflat, :media_directory))
    File.mkdir_p!(Application.get_env(:pinchflat, :metadata_directory))
    File.mkdir_p!(Application.get_env(:pinchflat, :extras_directory))
    File.mkdir_p!(Application.get_env(:pinchflat, :tmpfile_directory))
  end
end
