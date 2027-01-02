defmodule Pinchflat.Env do
  @moduledoc """
  Reads the settings that come from environment variables, for config/runtime.exs and the few
  places that need one while running.

  Two rules make it forgiving. A blank variable counts as not set, because a form with an empty
  box (Unraid's, for one) still passes the variable along. And a value that can't work stops the
  app with one plain sentence instead of a stack trace.
  """

  alias Pinchflat.Platform

  # On Windows, Erlang crashes on an environment variable with an emoji in it, like the path of a
  # folder. pinchfork-host.exe wraps those up before it starts us (see windows/host/env.go).
  @encoded "pinchfork-base64:"

  @off ~w(false 0 no off)
  @log_levels Enum.map(~w(debug info notice warning error)a, &to_string/1)

  @db_defaults %{"DB_HOST" => "pinchfork-db", "DB_PORT" => "5432", "DB_USER" => "pinchflat", "DB_NAME" => "pinchflat"}

  defmodule Error do
    @moduledoc "A setting that can't work. The message is written for the person who set it."
    defexception [:message]
  end

  @doc """
  The value of a variable, or the default when it's missing or blank.

  Returns binary() | term()
  """
  def get(name, default \\ nil) do
    case String.trim(System.get_env(name) || "") do
      "" -> default
      @encoded <> value -> Base.decode64!(value)
      value -> value
    end
  end

  @doc """
  The path in a variable, or the default. With forward slashes, also when it's written the
  Windows way.

  Returns binary() | nil
  """
  def path(name, default \\ nil), do: name |> get(default) |> Platform.normalize_path()

  @doc """
  Whether an on/off variable is on. Anything counts as on, except blank, false, 0, no and off.

  Returns boolean()
  """
  def on?(name), do: String.downcase(get(name, "false")) not in @off

  @doc """
  Whether this container also runs the database and the PO token server (ALL_IN_ONE), the way
  Unraid's app store installs it. rel/overlays/bin/docker_start does the work: it starts both and
  points DB_HOST, DB_PASSWORD and POT_PROVIDER_URL at them before the app starts.

  Returns boolean()
  """
  def all_in_one?, do: on?("ALL_IN_ONE")

  @doc """
  A whole number of at least 1.

  Returns integer(). Raises `Pinchflat.Env.Error`.
  """
  def positive_integer(name, default) do
    value = get(name, to_string(default))

    case Integer.parse(value) do
      {number, ""} when number >= 1 ->
        number

      _ ->
        raise Error,
              ~s(#{name} is set to "#{value}", but it has to be a whole number, 1 or higher. ) <>
                "Change it, or leave it empty to use #{default}."
    end
  end

  @doc """
  The address Pinchfork listens on. LISTEN_ADDRESS is for Windows, where it's 127.0.0.1 unless
  other devices may open Pinchfork. In a container it has to be reachable from outside.

  Returns :inet.ip_address(). Raises `Pinchflat.Env.Error`.
  """
  def listen_address(ipv6?) do
    default = if ipv6?, do: "::", else: "0.0.0.0"
    value = get("LISTEN_ADDRESS", default)

    case value |> String.to_charlist() |> :inet.parse_strict_address() do
      {:ok, address} ->
        address

      {:error, _} ->
        raise Error, ~s(LISTEN_ADDRESS is set to "#{value}", but it has to be an IP address, like 127.0.0.1.)
    end
  end

  @doc """
  Returns atom(). Raises `Pinchflat.Env.Error`.
  """
  def log_level do
    value = String.downcase(get("LOG_LEVEL", "info"))

    if value in @log_levels do
      String.to_existing_atom(value)
    else
      raise Error,
            ~s(LOG_LEVEL is set to "#{value}", but it has to be info or debug. Change it, or leave it empty to use info.)
    end
  end

  @doc """
  How to reach the database: from DATABASE_URL if it's set, otherwise from DB_PASSWORD, DB_HOST,
  DB_PORT, DB_USER and DB_NAME, of which only the password is required.

  The password can contain any character either way. In a DATABASE_URL the last @ is taken as
  the end of it.

  Returns %{host: binary(), port: integer(), user: binary(), pass: binary(), db: binary(),
  query: binary() | nil}. Raises `Pinchflat.Env.Error`.
  """
  def database do
    cond do
      url = get("DATABASE_URL") ->
        parse_database_url(url)

      password = get("DB_PASSWORD") ->
        database_from_parts(password)

      true ->
        raise Error, "No database password is set. Set DB_PASSWORD to the same password as your Postgres database."
    end
  end

  @doc """
  The same as a URL that Ecto can always read, with special characters escaped.

  Returns binary()
  """
  def database_url do
    %{host: host, port: port, user: user, pass: pass, db: db, query: query} = database()

    "ecto://#{escape(user)}:#{escape(pass)}@#{host}:#{port}/#{db}" <> if(query, do: "?#{query}", else: "")
  end

  @doc """
  The key that signs sessions. SECRET_KEY_BASE if it's set, otherwise one made for this install
  the first time and kept in the settings folder.

  Returns binary()
  """
  def secret_key_base(directory) do
    case get("SECRET_KEY_BASE") do
      nil -> stored_secret(Path.join(directory, "secret_key"))
      # Phoenix needs at least 64 bytes. Stretch a shorter one rather than refuse it.
      secret when byte_size(secret) < 64 -> Base.encode64(:crypto.hash(:sha512, secret))
      secret -> secret
    end
  end

  @doc """
  Runs `fun`. If a setting can't work, prints why in a box that stands out in the log and stops.
  """
  def explain_errors(fun) do
    fun.()
  rescue
    error in Error -> stop(error.message)
  end

  @doc """
  Prints why Pinchfork can't start and stops.
  """
  def stop(message) do
    line = String.duplicate("=", 78)

    IO.puts(:stderr, "\n#{line}\nPinchfork can't start.\n\n#{message}\n#{line}\n")
    System.halt(1)
  end

  defp database_from_parts(password) do
    part = &get(&1, @db_defaults[&1])

    %{
      host: part.("DB_HOST"),
      port: positive_integer("DB_PORT", 5432),
      user: part.("DB_USER"),
      pass: password,
      db: part.("DB_NAME"),
      query: nil
    }
  end

  defp parse_database_url(url) do
    with [_, rest] <- Regex.run(~r{^\w+://(.*)$}s, url),
         [_, userinfo, address] <- Regex.run(~r{^(.*)@([^@]*)$}s, rest),
         [_, host, port, db, query] <-
           Regex.run(~r{^(\[[^\]]+\]|[^:/?]+)(?::(\d+))?/([^?]+)(?:\?(.*))?$}, address <> optional_query(address)) do
      [user | pass] = String.split(userinfo, ":", parts: 2)

      %{
        host: host,
        port: if(port == "", do: 5432, else: String.to_integer(port)),
        user: unescape(user),
        pass: unescape(Enum.join(pass)),
        db: db,
        query: if(query == "", do: nil, else: query)
      }
    else
      _ ->
        raise Error,
              "DATABASE_URL isn't written the way Pinchfork expects. It looks like this:\n\n" <>
                "    ecto://pinchflat:your-password@pinchfork-db/pinchflat"
    end
  end

  # Regex.run leaves out groups at the end that didn't match
  defp optional_query(address), do: if(String.contains?(address, "?"), do: "", else: "?")

  # A password may be written escaped (%23) or as it is (50%off)
  defp unescape(text) do
    URI.decode(text)
  rescue
    ArgumentError -> text
  end

  defp escape(text), do: URI.encode(text, &URI.char_unreserved?/1)

  defp stored_secret(path) do
    with {:ok, contents} <- File.read(path),
         secret when byte_size(secret) >= 64 <- String.trim(contents) do
      secret
    else
      _ -> create_secret(path)
    end
  end

  # If it can't be saved, everyone has to sign in again after a restart. The folder check that
  # runs at startup explains what's wrong with the folder.
  defp create_secret(path) do
    secret = Base.encode64(:crypto.strong_rand_bytes(64))

    with :ok <- File.mkdir_p(Path.dirname(path)),
         :ok <- File.write(path, secret) do
      File.chmod(path, 0o600)
    end

    secret
  end
end
