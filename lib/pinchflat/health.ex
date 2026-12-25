defmodule Pinchflat.Health do
  @moduledoc """
  Checks shared by the Status page and the Problems notification: free disk space where
  downloads go, and whether the PO token server answers.
  """

  alias Pinchflat.Backups
  alias Pinchflat.Platform
  alias Pinchflat.YtDlp.PoTokenServer
  alias Pinchflat.Utils.FilesystemUtils

  @doc """
  Free space where downloads go. nil when it can't be read.

  Returns %{path, total, used, free, used_pct} | nil
  """
  def disk_usage(nil), do: nil

  def disk_usage(path) do
    case if(Platform.windows?(), do: windows_disk_space(path), else: df(path)) do
      [total, used, free] when total > 0 ->
        %{path: path, total: total, used: used, free: free, used_pct: round(used * 100 / total)}

      _ ->
        nil
    end
  rescue
    _ -> nil
  end

  defp df(path) do
    with {output, 0} <- System.cmd("df", ["-Pk", path], stderr_to_stdout: true),
         [_header, line | _] <- String.split(output, "\n", trim: true),
         [_fs, total, used, free | _] <- String.split(line) do
      Enum.map([total, used, free], &(String.to_integer(&1) * 1024))
    end
  end

  defp windows_disk_space(path) do
    with {output, 0} <- Platform.host_cmd(["disk", path], stderr_to_stdout: true) do
      output |> String.split() |> Enum.map(&String.to_integer/1)
    end
  end

  @doc """
  The folders Pinchfork depends on, and whether each one works: it can be written to, and it's a
  real folder on the computer rather than one inside the container, where everything would be
  lost at the next update. The setup wizard and the Status page show these.

  Options replace the check for a mount (for tests): `:outside_container?` (fn of a path).

  Returns [%{key: atom(), name: binary(), path: binary(), state: :ok | :warn | :bad,
  result: binary(), advice: binary() | nil}]
  """
  def folder_checks(opts \\ []) do
    outside? = Keyword.get(opts, :outside_container?, &outside_container?/1)
    config = fn key -> Application.get_env(:pinchflat, key) end

    [
      {:downloads, "Downloads folder", config.(:media_directory), [config.(:media_directory)], :bad,
       "Videos would be saved inside the container and lost the next time Pinchfork is updated."},
      {:config, "Settings folder", Path.dirname(config.(:extras_directory)),
       [config.(:extras_directory), config.(:metadata_directory)], :bad,
       "Your cookies, artwork and sign-in would be lost the next time Pinchfork is updated."},
      {:backups, "Backups folder", Backups.backup_dir(), [Backups.backup_dir()], :warn,
       "Backups would be lost the next time Pinchfork is updated."}
    ]
    |> Enum.map(fn {key, name, path, writable, unmapped_state, consequence} ->
      base = %{key: key, name: name, path: path}

      case {first_write_error(writable), outside?.(path)} do
        {nil, false} ->
          Map.merge(base, %{
            state: unmapped_state,
            result: "Not connected to a folder",
            advice: "#{consequence} Connect a folder on your computer to #{path} in your Docker setup, then restart."
          })

        {nil, _} ->
          Map.merge(base, %{state: :ok, result: free_text(path), advice: nil})

        {error, _} ->
          Map.merge(base, %{state: :bad, result: "Can't write to it", advice: write_advice(error, path)})
      end
    end)
  end

  # Only asked of the real image: the dev container keeps everything inside itself
  defp outside_container?(path) do
    if Application.get_env(:pinchflat, :env) == :prod, do: FilesystemUtils.outside_container?(path)
  end

  defp first_write_error(paths) do
    Enum.find_value(paths, fn path ->
      test_file = Path.join(path, ".pinchfork-write-test")

      case FilesystemUtils.write_p(test_file, "") do
        :ok ->
          File.rm(test_file)
          nil

        {:error, reason} ->
          reason
      end
    end)
  end

  defp free_text(path) do
    case disk_usage(path) do
      %{free: free} -> "#{human_size(free)} free"
      _ -> "Ready"
    end
  end

  defp write_advice(:enospc, _path), do: "The disk is full. Free up some space, then check again."

  defp write_advice(reason, path) do
    if Platform.windows?(), do: windows_write_advice(reason, path), else: docker_write_advice(reason, path)
  end

  defp windows_write_advice(:erofs, path), do: "#{Platform.display_path(path)} is read-only."

  defp windows_write_advice(_reason, path) do
    "Pinchfork isn't allowed to write to #{Platform.display_path(path)}, or the drive isn't there. " <>
      "Run Pinchfork's installer again: it gives Pinchfork the folder you pick."
  end

  defp docker_write_advice(:erofs, path),
    do: "The folder connected to #{path} is read-only. Allow writing to it in your Docker setup, then restart."

  defp docker_write_advice(_reason, path) do
    "Pinchfork isn't allowed to write to the folder connected to #{path}. Change the folder's permissions, " <>
      "or run Pinchfork as the user that owns it, then restart."
  end

  defp human_size(bytes) when bytes >= 1_000_000_000_000, do: "#{Float.round(bytes / 1_000_000_000_000, 1)} TB"
  defp human_size(bytes) when bytes >= 1_000_000_000, do: "#{Float.round(bytes / 1_000_000_000, 1)} GB"
  defp human_size(bytes), do: "#{div(bytes, 1_000_000)} MB"

  @doc """
  Under 5% or 20 GB free is :bad; under 15% is :warn.
  """
  def disk_state(%{free: free, used_pct: pct}) do
    cond do
      pct >= 95 or free < 20 * 1_000_000_000 -> :bad
      pct >= 85 -> :warn
      true -> :ok
    end
  end

  @doc """
  The problems right now, as %{key => message}. Options replace the checks (for tests):
  `:po_status` (fn returning :up | :down | :not_set_up) and `:disk` (fn returning a disk_usage/1 map or nil).
  """
  def problems(opts \\ []) do
    po_status = Keyword.get(opts, :po_status, &PoTokenServer.status/0)
    disk = Keyword.get(opts, :disk, fn -> disk_usage(Application.get_env(:pinchflat, :media_directory)) end)

    po =
      if po_status.() == :down,
        do: %{"po_token" => "The PO token server isn't answering. Downloads that need a token will fail."},
        else: %{}

    space =
      case disk.() do
        %{} = usage ->
          if disk_state(usage) == :bad,
            do: %{"disk" => "The download disk is nearly full: #{gigabytes(usage.free)} free."},
            else: %{}

        nil ->
          %{}
      end

    Map.merge(po, space)
  end

  @doc """
  What's sent when a problem is fixed.
  """
  def fixed_message("po_token"), do: "The PO token server is answering again."
  def fixed_message("disk"), do: "The download disk has enough free space again."
  def fixed_message(key), do: "#{key} is fixed."

  defp gigabytes(bytes), do: "#{Float.round(bytes / 1_000_000_000, 1)} GB"
end
