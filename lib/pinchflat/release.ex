defmodule Pinchflat.Release do
  @moduledoc """
  Used for executing DB release tasks when run in production without Mix
  installed.
  """
  @app :pinchflat

  require Logger

  alias Pinchflat.Env
  alias Pinchflat.Backups
  alias Pinchflat.Platform
  alias Pinchflat.Utils.FilesystemUtils

  def migrate do
    load_app()
    hide_old_addresses_in_logs()
    wait_for_database()
    back_up_before_update()

    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
    end
  end

  def rollback(repo, version) do
    load_app()
    {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to: version))
  end

  @doc """
  Gives a user a new random password and prints it. Run from the host with:

      docker exec -it pinchfork /app/bin/reset_password <username>

  On Windows it's in the Start menu, and the username is in PINCHFORK_USERNAME.
  """
  def reset_password, do: "PINCHFORK_USERNAME" |> Env.get("") |> reset_password()

  def reset_password(username) when is_binary(username) do
    load_app()
    Application.ensure_all_started(:ssl)

    {:ok, _, _} =
      Ecto.Migrator.with_repo(Pinchflat.Repo, fn _repo ->
        case Pinchflat.Repo.get_by(Pinchflat.Accounts.User, username: username) do
          nil ->
            IO.puts("No user named #{inspect(username)}.")

          user ->
            new_password = 18 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
            {:ok, _} = Pinchflat.Accounts.reset_user_password(user, new_password)
            IO.puts("New password for #{user.username}: #{new_password}")
            IO.puts("Sign in with it, then change it in Settings > General.")
        end
      end)

    :ok
  end

  def check_file_permissions do
    load_app()

    docker_directories =
      if Platform.windows?(), do: [], else: ["/config", "/downloads", "/etc/yt-dlp", "/etc/yt-dlp/plugins"]

    directories =
      docker_directories
      |> Kernel.++([
        Application.get_env(:pinchflat, :media_directory),
        Application.get_env(:pinchflat, :tmpfile_directory),
        Application.get_env(:pinchflat, :extras_directory),
        Application.get_env(:pinchflat, :metadata_directory),
        Application.get_env(:tzdata, :data_dir)
      ])
      |> Enum.uniq()
      |> Enum.filter(&(&1 != nil))

    Enum.each(directories, fn dir ->
      Logger.info("Checking permissions for #{dir}")
      filepath = Path.join([dir, ".keep"])

      case FilesystemUtils.write_p(filepath, "") do
        :ok ->
          Logger.info("Permissions OK")

        {:error, :eacces} ->
          Env.stop(permission_denied_message(dir))

        {:error, :enospc} ->
          Env.stop("The disk with the folder #{dir} is full. Free up some space and start Pinchfork again.")

        {:error, :erofs} ->
          Env.stop(read_only_message(dir))

        {:error, reason} ->
          Env.stop("Pinchfork can't write to the folder #{dir} (#{:file.format_error(reason)}).")
      end
    end)
  end

  # The database container can take a while to start, longer on a slow disk, so give it time. A
  # wrong password won't fix itself: say so, instead of restarting over and over with an error
  # that only makes sense to a programmer.
  defp wait_for_database(attempts_left \\ 30) do
    case database_problem() do
      nil ->
        :ok

      {:wait, _message} when attempts_left > 0 ->
        if attempts_left == 30, do: IO.puts("Waiting for the database to be ready…")
        Process.sleep(2_000)
        wait_for_database(attempts_left - 1)

      {_, message} ->
        Env.stop(message)
    end
  end

  @doc false
  # Asked with psql, which is in the image for backups: it gives one clear reason, where the
  # Elixir driver logs a page of its own
  def database_problem(%{host: host, port: port, user: user, pass: pass, db: db} \\ Env.database()) do
    args = ["-h", host, "-p", to_string(port), "-U", user, "-d", db, "--no-password", "-Atc", "SELECT 1"]
    env = [{"PGPASSWORD", pass}, {"PGCONNECT_TIMEOUT", "5"}, {"LC_ALL", "C"}]
    psql = System.find_executable("psql")

    case psql && System.cmd(psql, args, env: env, stderr_to_stdout: true) do
      nil ->
        nil

      {_output, 0} ->
        nil

      {output, _} ->
        cond do
          output =~ "authentication failed" or output =~ "no password supplied" ->
            {:stop,
             "The database didn't accept the password for the user \"#{user}\".\n\n" <>
               "The password Pinchfork uses (DB_PASSWORD, or the one inside DATABASE_URL) has to be the same as\n" <>
               "POSTGRES_PASSWORD on the database container.\n\n" <>
               "Changed it after the first start? The database keeps the password it was created with, so put\n" <>
               "the old one back in both places."}

          output =~ ~r/database .* does not exist/ ->
            {:stop, "The database server at #{host} works, but it has no database called \"#{db}\". Check DB_NAME."}

          output =~ "could not translate host name" ->
            {:wait,
             "There's no database server called \"#{host}\".\n\n" <>
               "Check that the database container is running, that it's on the same Docker network as\n" <>
               "Pinchfork, and that DB_HOST (or DATABASE_URL) has its name."}

          true ->
            {:wait,
             "The database at #{host}:#{port} isn't answering.\n\n" <>
               "Check that the database container is running, and look in its log for the reason if it isn't.\n\n" <>
               "It said: #{String.trim(output)}"}
        end
    end
  end

  # An update that changes the database can't be undone by going back to the old version, so keep
  # a copy from before. Not being able to make one isn't a reason to refuse to start.
  defp back_up_before_update do
    if update_pending?() do
      with :ok <- Backups.directory_status(),
           {:ok, filename} <- Backups.create_backup(:before_update) do
        IO.puts("Backed up the database before updating it: #{filename}")
      else
        problem -> IO.puts("Couldn't back up the database before updating it: #{inspect(problem)}")
      end
    end
  end

  # Whether an existing database (not a new, empty one) is about to change
  defp update_pending? do
    {:ok, pending?, _} =
      Ecto.Migrator.with_repo(Pinchflat.Repo, fn repo ->
        statuses = repo |> Ecto.Migrator.migrations() |> Enum.map(&elem(&1, 0))

        :up in statuses and :down in statuses
      end)

    pending?
  end

  # Notification addresses used to be written to the log, passwords and tokens included
  defp hide_old_addresses_in_logs do
    log_path = Application.get_env(@app, :log_path)

    for path <- Path.wildcard("#{log_path}*") do
      with {:ok, contents} <- File.read(path),
           true <- contents =~ ~r{/apprise called with:[^\n]*://} do
        File.write(path, Regex.replace(~r{(/apprise called with:)[^\n]*://[^\n]*}, contents, "\\1 (address hidden)"))
      end
    end
  end

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    Application.load(@app)
  end

  defp read_only_message(dir) do
    if Platform.windows?(),
      do: "The folder #{dir} is read-only.",
      else: "The folder connected to #{dir} is read-only. Allow writing to it in your Docker settings."
  end

  defp permission_denied_message(dir) do
    if Platform.windows?(), do: windows_permission_message(dir), else: docker_permission_message(dir)
  end

  defp windows_permission_message(dir) do
    """
    It isn't allowed to write to the folder #{dir}.

    Pinchfork runs as its own Windows user. Give that user the folder, in a Command Prompt that you
    open with "Run as administrator":

        icacls "#{String.replace(dir, "/", "\\")}" /grant "NT SERVICE\\Pinchfork:(OI)(CI)M"
    """
  end

  defp docker_permission_message(dir) do
    {user, _} = System.cmd("id", ["-u"])
    {group, _} = System.cmd("id", ["-g"])

    """
    It isn't allowed to write to the folder connected to #{dir}.

    Pinchfork runs as user #{String.trim(user)}, group #{String.trim(group)}. Either give that user the folder, on the
    computer that runs Docker:

        sudo chown -R #{String.trim(user)}:#{String.trim(group)} /the/folder/you/connected/to#{dir}

    or set PUID and PGID to the user and group that already own the folder.\
    """
  end
end
