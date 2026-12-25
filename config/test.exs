import Config

# Like Env.path/2 does, which isn't compiled yet when this is read
tmp_dir = if match?({:win32, _}, :os.type()), do: String.replace(System.tmp_dir!(), "\\", "/"), else: System.tmp_dir!()

# On Windows these are all copies of the program in windows/mocks
mock_extension = if match?({:win32, _}, :os.type()), do: ".exe", else: ".sh"
yt_dlp_mock = Path.join([File.cwd!(), "test/support/scripts/yt-dlp-mocks", "repeater" <> mock_extension])

config :pinchflat,
  # Specifying backend data here makes mocking and local testing SUPER easy
  yt_dlp_executable: yt_dlp_mock,
  apprise_executable: yt_dlp_mock,
  media_directory: Path.join([tmp_dir, "test", "media"]),
  metadata_directory: Path.join([tmp_dir, "test", "metadata"]),
  tmpfile_directory: Path.join([tmp_dir, "test", "tmpfiles"]),
  file_watcher_poll_interval: 50

config :pinchflat, Oban, testing: :manual

# Cheap password hashing so the suite stays fast (production uses 210,000 iterations)
config :pinchflat, password_iterations: 1_000

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
#
# Fork note: in CI we run against a Postgres container. DATABASE_URL overrides the
# localhost defaults so the test suite can find the CI database service without
# modifying the standard local dev setup.
if database_url = System.get_env("DATABASE_URL") do
  config :pinchflat, Pinchflat.Repo,
    url: database_url,
    database: "pinchflat_test#{System.get_env("MIX_TEST_PARTITION")}",
    pool: Ecto.Adapters.SQL.Sandbox,
    pool_size: System.schedulers_online() * 2
else
  config :pinchflat, Pinchflat.Repo,
    username: "postgres",
    password: "postgres",
    hostname: "localhost",
    database: "pinchflat_test#{System.get_env("MIX_TEST_PARTITION")}",
    pool: Ecto.Adapters.SQL.Sandbox,
    pool_size: System.schedulers_online() * 2
end

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :pinchflat, PinchflatWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "1Mp1Qr5+euvQn3UdcwW6oZn0HGE7f3vgV44dnKJd6t9PIwe7aiVg/L5QN7460biH",
  server: false

# In test we don't send emails.

config :logger, level: :critical

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime
