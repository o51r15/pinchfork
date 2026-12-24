defmodule Pinchflat.Release do
  @moduledoc """
  Used for executing DB release tasks when run in production without Mix
  installed.
  """
  @app :pinchflat

  require Logger

  alias Pinchflat.Env
  alias Pinchflat.Utils.FilesystemUtils

  def migrate do
    load_app()
    hide_old_addresses_in_logs()
    wait_for_database()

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
  """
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

    directories =
      [
        "/config",
        "/downloads",
        "/etc/yt-dlp",
        "/etc/yt-dlp/plugins",
        Application.get_env(:pinchflat, :media_directory),
        Application.get_env(:pinchflat, :tmpfile_directory),
        Application.get_env(:pinchflat, :extras_directory),
        Application.get_env(:pinchflat, :metadata_directory),
        Application.get_env(:tzdata, :data_dir)
      ]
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
          Env.stop("The folder connected to #{dir} is read-only. Allow writing to it in your Docker settings.")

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

      {:wait, message} when attempts_left > 0 ->
        if attempts_left == 30, do: IO.puts("Waiting for the database to be ready…")
        _ = message
        Process.sleep(2_000)
        wait_for_database(attempts_left - 1)

      {_, message} ->
        Env.stop(message)
    end
  end

  defp database_problem do
    config = Application.fetch_env!(@app, Pinchflat.Repo)
    %{host: host, port: port, user: user, db: db} = Env.database()

    case connect(config) do
      :up ->
        nil

      {:error, %{postgres: %{code: code}}} when code in [:invalid_password, :invalid_authorization_specification] ->
        {:stop,
         "The database didn't accept the password for the user \"#{user}\".\n\n" <>
           "The password Pinchfork uses (DB_PASSWORD, or the one inside DATABASE_URL) has to be the same as\n" <>
           "POSTGRES_PASSWORD on the database container.\n\n" <>
           "Changed it after the first start? The database keeps the password it was created with, so put\n" <>
           "the old one back in both places."}

      :down ->
        {:stop, "The database server at #{host} works, but it has no database called \"#{db}\". Check DB_NAME."}

      error ->
        if inspect(error) =~ "nxdomain" do
          {:wait,
           "There's no database server called \"#{host}\".\n\n" <>
             "Check that the database container is running, that it's on the same Docker network as\n" <>
             "Pinchfork, and that DB_HOST (or DATABASE_URL) has its name."}
        else
          {:wait,
           "The database at #{host}:#{port} isn't answering.\n\n" <>
             "Check that the database container is running, and look in its log for the reason if it isn't."}
        end
    end
  end

  # Quietly: the driver logs every failed try, which would bury the explanation
  defp connect(config) do
    level = Logger.level()
    Logger.configure(level: :none)

    {:ok, _} = Application.ensure_all_started(:postgrex)
    {:ok, _} = Application.ensure_all_started(:ecto_sql)

    config
    |> Keyword.merge(Ecto.Repo.Supervisor.parse_url(config[:url]))
    |> then(&Ecto.Adapters.Postgres.storage_status(Keyword.put(&1, :maintenance_database, &1[:database])))
  after
    Logger.configure(level: Application.get_env(:logger, :level, :info))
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

  defp permission_denied_message(dir) do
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
