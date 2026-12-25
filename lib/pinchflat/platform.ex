defmodule Pinchflat.Platform do
  @moduledoc """
  What's different when Pinchfork runs directly on Windows instead of in its Linux container.

  Paths are kept with forward slashes everywhere, which Windows accepts too: C:/Videos/a.mp4.
  yt-dlp and Windows itself answer with backslashes, so those are turned around where they come
  in. That way the same file always has the same path.
  """

  @restart_exit_code 75

  @path_keys ~w(filename _filename filepath infojson_filename)

  @doc """
  Returns boolean()
  """
  def windows?(os \\ :os.type()), do: match?({:win32, _}, os)

  @doc """
  A path with forward slashes. Does nothing on Linux, where a backslash can be part of a name.

  Returns binary() | nil
  """
  def normalize_path(path, os \\ :os.type())
  def normalize_path(nil, _os), do: nil

  def normalize_path(path, {:win32, _}) do
    path
    |> String.replace("\\", "/")
    # Windows' notation for long paths, which only some programs understand
    |> String.replace(~r{^//\?/UNC/}i, "//")
    |> String.replace_prefix("//?/", "")
  end

  def normalize_path(path, _os), do: path

  @doc """
  A path like the system itself writes it, to show to people.

  Returns binary() | nil
  """
  def display_path(path, os \\ :os.type())
  def display_path(nil, _os), do: nil
  def display_path(path, os), do: if(windows?(os), do: String.replace(path, "/", "\\"), else: path)

  @doc """
  The same for every path in what yt-dlp says about a video, wherever it is in there.

  Returns the same term()
  """
  def normalize_paths(term, os \\ :os.type()) do
    if windows?(os), do: walk(term, os), else: term
  end

  @doc """
  Teaches Erlang to use files with an emoji in their name, which it can't on Windows. The file
  tooling/windows/patch_file_module.exs explains how, and makes what's loaded here.

  Has to run before anything touches the user's files, so config/runtime.exs does it.

  Returns :ok
  """
  def load_file_module do
    if windows?() and not function_exported?(:file, :pf_patched, 0) do
      path = Path.join(:code.priv_dir(:pinchflat), "windows/file.beam")
      beam = File.read!(path)

      :code.unstick_mod(:file)
      {:module, :file} = :code.load_binary(:file, String.to_charlist(path), beam)
    end

    :ok
  end

  @doc """
  Restarts Pinchfork. On Windows, Erlang can't start over inside the same program: its encryption
  fails to load a second time. So there it stops, with an exit code that tells the Pinchfork
  service (windows/host/service.go) to start it again right away.
  """
  def restart(os \\ :os.type()) do
    if windows?(os), do: System.stop(@restart_exit_code), else: :init.restart()
  end

  @doc """
  Stops Pinchfork when its input closes, if STOP_WHEN_STDIN_CLOSES is on. That's how the Windows
  service asks: Windows has nothing like the signal Docker sends.

  Returns :ok
  """
  def stop_when_stdin_closes do
    if Pinchflat.Env.on?("STOP_WHEN_STDIN_CLOSES"), do: spawn(&wait_for_end_of_stdin/0)

    :ok
  end

  defp wait_for_end_of_stdin do
    if is_binary(IO.read(:stdio, :line)), do: wait_for_end_of_stdin(), else: System.stop(0)
  end

  @doc """
  The file that swallows whatever is written to it.
  """
  def null_device(os \\ :os.type()), do: if(windows?(os), do: "NUL", else: "/dev/null")

  @doc """
  Runs pinchfork-host.exe, the part of Pinchfork that does what only Windows itself can.
  Windows only. Takes the same options as `System.cmd/3`.

  On Windows, Erlang loses empty arguments and emoji, and changes backslashes in front of
  quotes. As one piece of base64 they arrive as they are.

  Returns {binary(), integer()}
  """
  def host_cmd(args, opts \\ []) do
    encoded = args |> Enum.join("\0") |> Base.encode64()

    System.cmd(host_executable(), ["encoded", encoded], opts)
  end

  defp host_executable, do: Path.join(:code.priv_dir(:pinchflat), "pinchfork-host.exe")

  defp walk(%{} = map, os) do
    Map.new(map, fn
      {key, value} when key in @path_keys and is_binary(value) -> {key, normalize_path(value, os)}
      {key, value} -> {key, walk(value, os)}
    end)
  end

  defp walk(list, os) when is_list(list), do: Enum.map(list, &walk(&1, os))
  defp walk(other, _os), do: other
end
