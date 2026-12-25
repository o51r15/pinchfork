defmodule Pinchflat.Utils.CliUtils do
  @moduledoc """
  Utility methods for working with CLI executables
  """

  require Logger

  alias Pinchflat.Utils.StringUtils

  @doc """
  Wraps a command in a program that stops it, with everything it
  started, if stdin is closed. Useful for stopping commands if the
  job runner is cancelled. That's a shell script, or on Windows the
  program in windows/host.

  Delegates to `System.cmd/3` and any options/output
  are passed through. Custom options can be passed in.

  Custom options:
    - logging_arg_override: if set, the passed value will be logged in place of
      the actual arguments passed to the command
    - failure_log_level: the level a failed command is logged at. Defaults to :error
    - hide_in_log: a list of texts to replace with "(hidden)" in the output that's logged

  Without a command (it isn't installed), it's the exit code a shell gives for that, 127.

  Returns {binary(), integer()}
  """
  def wrap_cmd(command, args, passthrough_opts \\ [], opts \\ [])

  def wrap_cmd(nil, _args, _passthrough_opts, _opts), do: {"The program isn't installed", 127}

  def wrap_cmd(command, args, passthrough_opts, opts) do
    {wrapper_command, actual_command} = wrapper(:os.type(), [command] ++ args)
    command_opts = set_command_opts() ++ passthrough_opts
    logging_arg_override = Keyword.get(opts, :logging_arg_override, Enum.join(args, " "))

    Logger.info("[command_wrapper]: #{command} called with: #{logging_arg_override}")

    {output, status} = System.cmd(wrapper_command, actual_command, command_opts)
    logged_output = hide(output, Keyword.get(opts, :hide_in_log, []))
    log_cmd_result(command, logging_arg_override, status, logged_output, Keyword.get(opts, :failure_log_level, :error))

    {output, status}
  end

  @doc """
  Parses a list of command options into a list of strings suitable for passing to
  `System.cmd/3`.

  We want to satisfy the following behaviours:
    1. If the key is an atom, convert it to a string and convert it to kebab case (for convenience)
    2. If the key is a string, assume we want it as-is and don't convert it
    3. If the key is accompanied by a value, append the value to the list
    4. If the key is not accompanied by a value, assume it's a flag and PREpend it to the list

  Returns [binary()]
  """
  def parse_options(command_opts) do
    command_opts
    |> List.wrap()
    |> Enum.reduce([], &parse_option/2)
  end

  defp parse_option({k, v}, acc) when is_atom(k) do
    stringified_key = StringUtils.to_kebab_case(Atom.to_string(k))

    parse_option({"--#{stringified_key}", v}, acc)
  end

  defp parse_option({k, v}, acc) when is_binary(k) do
    acc ++ [k, to_string(v)]
  end

  defp parse_option(arg, acc) when is_atom(arg) do
    stringified_arg =
      arg
      |> Atom.to_string()
      |> StringUtils.to_kebab_case()

    parse_option("--#{stringified_arg}", acc)
  end

  defp parse_option(arg, acc) when is_binary(arg) do
    acc ++ [arg]
  end

  # On Windows, Erlang loses empty arguments and emoji, and changes backslashes in front of
  # quotes. As one piece of base64 they arrive as they are.
  defp wrapper({:win32, _}, command) do
    encoded = command |> Enum.join("\0") |> Base.encode64()

    {Path.join(:code.priv_dir(:pinchflat), "pinchfork-host.exe"), ["run-encoded", encoded]}
  end

  defp wrapper(_, command), do: {Path.join(:code.priv_dir(:pinchflat), "cmd_wrapper.sh"), command}

  defp hide(output, texts) do
    Enum.reduce(texts, output, &String.replace(&2, &1, "(hidden)"))
  end

  defp log_cmd_result(command, logging_arg_override, status, output, failure_log_level) do
    log_message = "[command_wrapper]: #{command} called with: #{logging_arg_override} exited: #{status} with: #{output}"
    log_level = if status == 0, do: :debug, else: failure_log_level

    Logger.log(log_level, log_message)
  end

  defp set_command_opts do
    # This resolves an issue where yt-dlp would attempt to write to a read-only directory
    # if you scanned a new video with `--windows-filenames` enabled. Hopefully can be removed
    # in the future.
    [
      cd: Application.get_env(:pinchflat, :tmpfile_directory)
    ]
  end
end
