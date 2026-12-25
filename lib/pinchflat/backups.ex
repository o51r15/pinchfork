defmodule Pinchflat.Backups do
  @moduledoc """
  Handles database backup creation, listing, and deletion.

  Backups are stored as gzipped pg_dump files in /backups, which is expected
  to be a mounted host volume. The name says how each was made:
    pinchfork-backup-YYYY-MM-DDTHH-MM-SS.sql.gz          by hand, uploaded, or before a restore
    pinchfork-automatic-YYYY-MM-DDTHH-MM-SS.sql.gz       every day
    pinchfork-before-update-YYYY-MM-DDTHH-MM-SS.sql.gz   before an update changes the database

  The newest 10 of each kind are kept.
  """

  require Logger

  alias Pinchflat.Env
  alias Pinchflat.Platform
  alias Pinchflat.Utils.Gzip

  @max_backups 10
  @prefixes %{
    manual: "pinchfork-backup-",
    automatic: "pinchfork-automatic-",
    before_update: "pinchfork-before-update-"
  }

  # Configurable so tests can point it somewhere temporary
  def backup_dir, do: Application.get_env(:pinchflat, :backup_directory, "/backups")
  def max_backups, do: @max_backups

  @doc """
  Whether backups can be written: the folder exists and is writable.

  Returns :ok | :missing | :read_only
  """
  def directory_status(dir \\ backup_dir()) do
    case File.stat(dir) do
      {:ok, %File.Stat{type: :directory, access: access}} when access in [:read_write, :write] -> :ok
      {:ok, %File.Stat{type: :directory}} -> :read_only
      _ -> :missing
    end
  end

  @doc """
  Whether the folder is its own mount (a volume from the host) rather than part of the
  container's filesystem, where backups would be lost when the container is recreated.
  Reads /proc/self/mountinfo, so it only knows on Linux.

  Returns true | false | nil (can't tell)
  """
  def mounted?(dir \\ backup_dir(), mountinfo_path \\ "/proc/self/mountinfo") do
    case File.read(mountinfo_path) do
      # The 5th field of each line is the mount point
      {:ok, contents} ->
        contents
        |> String.split("\n", trim: true)
        |> Enum.any?(fn line -> Enum.at(String.split(line, " "), 4) == dir end)

      _ ->
        nil
    end
  end

  @doc """
  Returns a list of existing backups sorted newest first.
  Each entry: %{filename, filepath, kind, size_bytes, created_at}
  """
  def list_backups do
    case File.ls(backup_dir()) do
      {:ok, files} ->
        files
        |> Enum.filter(&String.ends_with?(&1, ".sql.gz"))
        |> Enum.map(&build_backup_entry/1)
        |> Enum.reject(&is_nil/1)
        |> Enum.sort_by(& &1.created_at, {:desc, DateTime})

      {:error, reason} ->
        Logger.warning("Could not list backups directory: #{inspect(reason)}")
        []
    end
  end

  @doc """
  Creates a new backup of the Postgres database. `kind` is :manual, :automatic or :before_update.
  Runs pg_dump, gzips the output.
  Enforces retention by deleting oldest backups over the limit.

  Returns {:ok, filename} | {:error, reason}
  """
  def create_backup(kind \\ :manual) do
    with {:ok, db_config} <- parse_database_url(),
         {:ok, filename} <- run_pg_dump(db_config, kind) do
      enforce_retention(kind)
      {:ok, filename}
    end
  end

  @doc """
  Deletes a backup by filename. Sanitizes the filename to prevent path traversal.

  Returns :ok | {:error, reason}
  """
  def delete_backup(filename) do
    safe_name = Path.basename(filename)
    filepath = Path.join(backup_dir(), safe_name)

    if String.ends_with?(safe_name, ".sql.gz") && File.exists?(filepath) do
      File.rm(filepath)
    else
      {:error, :not_found}
    end
  end

  @doc """
  Returns the full path for a backup filename. Sanitizes to prevent path traversal.
  Returns nil if the file doesn't exist or isn't a valid backup file.
  """
  def backup_path(filename) do
    safe_name = Path.basename(filename)
    filepath = Path.join(backup_dir(), safe_name)

    if String.ends_with?(safe_name, ".sql.gz") && File.exists?(filepath) do
      filepath
    else
      nil
    end
  end

  # ---------------------------------------------------------------------------
  # Private
  # ---------------------------------------------------------------------------

  defp build_backup_entry(filename) do
    filepath = Path.join(backup_dir(), filename)

    case File.stat(filepath) do
      {:ok, %File.Stat{size: size, mtime: mtime}} ->
        created_at =
          mtime
          |> NaiveDateTime.from_erl!()
          |> DateTime.from_naive!("Etc/UTC")

        %{filename: filename, filepath: filepath, kind: kind_of(filename), size_bytes: size, created_at: created_at}

      {:error, _} ->
        nil
    end
  end

  # Anything else (an uploaded or renamed file) counts as made by hand
  defp kind_of(filename) do
    Enum.find_value(@prefixes, :manual, fn {kind, prefix} -> if String.starts_with?(filename, prefix), do: kind end)
  end

  @doc false
  # Also used by Backups.Restore
  def parse_database_url do
    {:ok, Env.database()}
  rescue
    error in Env.Error -> {:error, error.message}
  end

  # Two backups in the same second would get the same name, and the second would replace the first
  defp free_sql_filename(kind) do
    timestamp = DateTime.utc_now() |> Calendar.strftime("%Y-%m-%dT%H-%M-%S")
    sql_filename = "#{@prefixes[kind]}#{timestamp}.sql"

    if File.exists?(Path.join(backup_dir(), sql_filename <> ".gz")) do
      Process.sleep(200)
      free_sql_filename(kind)
    else
      sql_filename
    end
  end

  defp run_pg_dump(%{host: host, port: port, user: user, pass: pass, db: db}, kind) do
    sql_filename = free_sql_filename(kind)
    gz_filename = "#{sql_filename}.gz"
    sql_path = Path.join(dump_dir(), sql_filename)
    gz_path = Path.join(backup_dir(), gz_filename)

    dump_args = [
      "-h",
      host,
      "-p",
      to_string(port),
      "-U",
      user,
      "-d",
      db,
      "--no-password",
      # So it can be restored where the database user has another name
      "--no-owner",
      "--no-privileges",
      "--format=plain",
      "--file=#{sql_path}"
    ]

    case System.cmd("pg_dump", dump_args,
           env: [{"PGPASSWORD", pass}],
           stderr_to_stdout: true
         ) do
      {_output, 0} ->
        result = Gzip.compress(sql_path, gz_path)
        File.rm(sql_path)

        case result do
          :ok ->
            Logger.info("Backup created: #{gz_filename}")
            {:ok, gz_filename}

          {:error, reason} ->
            File.rm(gz_path)
            Logger.error("Compressing the backup failed: #{reason}")
            {:error, "Compression failed: #{reason}"}
        end

      {output, exit_code} ->
        File.rm(sql_path)
        Logger.error("pg_dump failed (exit #{exit_code}): #{output}")
        {:error, "pg_dump failed (exit #{exit_code}): #{String.slice(output, 0, 500)}"}
    end
  end

  # On Windows, PostgreSQL's programs only understand paths in the PC's own alphabet, and the
  # backups folder can have any name. The temporary folder is ours, with a plain name.
  defp dump_dir, do: if(Platform.windows?(), do: System.tmp_dir!(), else: backup_dir())

  defp enforce_retention(kind) do
    list_backups()
    |> Enum.filter(&(&1.kind == kind))
    |> Enum.drop(@max_backups)
    |> Enum.each(fn backup ->
      Logger.info("Retention: deleting old backup #{backup.filename}")
      File.rm(backup.filepath)
    end)
  end
end
