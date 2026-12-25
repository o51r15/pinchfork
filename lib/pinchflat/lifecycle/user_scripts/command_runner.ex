defmodule Pinchflat.Lifecycle.UserScripts.CommandRunner do
  @moduledoc """
  Runs custom user commands commands using the `System.cmd/3` function

  In Docker that's the file `lifecycle`, which gets the event and the data as its two arguments.

  On Windows it's `lifecycle.ps1`, `lifecycle.bat` or `lifecycle.exe`. There the second argument
  is the path of a JSON file with the data. The data has titles in it that anyone on YouTube can
  choose, and a batch file would run part of a title like `"&calc`. It also wouldn't fit: a
  Windows command can't be longer than about 32,000 characters.
  """

  require Logger

  alias Pinchflat.Platform
  alias Pinchflat.Utils.CliUtils
  alias Pinchflat.Utils.FilesystemUtils
  alias Pinchflat.Lifecycle.UserScripts.UserScriptCommandRunner

  @behaviour UserScriptCommandRunner

  @event_types [
    :app_init,
    :media_pre_download,
    :media_downloaded,
    :media_deleted
  ]

  @doc """
  Runs the user script command for the given event type. Passes the event
  and the encoded data to the user script command.

  This function will succeed in almost all cases, even if the user script command
  failed - this is because I don't want bad scripts to stop the whole process.
  If something fails, it'll be logged and returned BUT the tuple will always
  start with {:ok, ...}.

  The only things that can cause a true failure are passing in an invalid event
  type or if the passed data cannot be encoded into JSON - both indicative of
  failures in the development process.

  Returns {:ok, :no_executable} | {:ok, output, exit_code}
  """
  @impl UserScriptCommandRunner
  def run(event_type, encodable_data) when event_type in @event_types do
    case backend_executable() do
      {:ok, :no_executable} ->
        {:ok, :no_executable}

      {:ok, executable_path} ->
        {:ok, encoded_data} = Phoenix.json_library().encode(encodable_data)

        {output, exit_code} =
          if Platform.windows?(),
            do: run_on_windows(executable_path, event_type, encoded_data),
            else: run_script(executable_path, [to_string(event_type), encoded_data])

        {:ok, output, exit_code}
    end
  end

  def run(event_type, _encodable_data) do
    raise ArgumentError, "Invalid event type: #{inspect(event_type)}"
  end

  @doc """
  The name of the empty script that's made for the user to fill in.

  Returns binary()
  """
  def default_script_name, do: hd(script_names())

  defp script_names do
    if Platform.windows?(), do: ["lifecycle.ps1", "lifecycle.bat", "lifecycle.exe"], else: ["lifecycle"]
  end

  defp run_script(command, args), do: CliUtils.wrap_cmd(command, args, [], logging_arg_override: "[suppressed]")

  defp run_on_windows(script, event_type, encoded_data) do
    data_file = FilesystemUtils.generate_metadata_tmpfile(:json)

    try do
      File.write!(data_file, encoded_data)
      # With backslashes: many Windows commands take a / as the start of an option
      args = [to_string(event_type), String.replace(data_file, "/", "\\")]

      if Path.extname(script) == ".ps1",
        do:
          run_script("powershell.exe", ~w(-NoProfile -NonInteractive -ExecutionPolicy Bypass -File) ++ [script | args]),
        else: run_script(script, args)
    after
      File.rm(data_file)
    end
  end

  defp backend_executable do
    base_dir = Application.get_env(:pinchflat, :extras_directory)

    script_names()
    |> Enum.map(&Path.join([base_dir, "user-scripts", &1]))
    |> Enum.find(&FilesystemUtils.exists_and_nonempty?/1)
    |> case do
      nil ->
        Logger.info("User scripts lifecyle file either not present or is empty. Skipping.")

        {:ok, :no_executable}

      filepath ->
        {:ok, filepath}
    end
  end
end
