import Config

alias Pinchflat.Env

Pinchflat.Platform.load_file_module()

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/pinchflat start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :pinchflat, PinchflatWeb.Endpoint, server: true
end

config :pinchflat,
  basic_auth_username: Env.get("BASIC_AUTH_USERNAME"),
  basic_auth_password: Env.get("BASIC_AUTH_PASSWORD")

# Some users may want to increase the number of workers that use yt-dlp to improve speeds
# Others may want to decrease the number of these workers to lessen the chance of an IP ban
yt_dlp_worker_count = Env.explain_errors(fn -> Env.positive_integer("YT_DLP_WORKER_CONCURRENCY", 2) end)

# Controls yt-dlp update behavior. Supported values:
#   - "stable" (default) - updates to latest stable release daily
#   - "nightly" - updates to latest nightly build daily
#   - "master" - updates to latest master build daily
#   - "pinned" or "none" - disables automatic updates entirely
#   - A specific version like "2025.12.08" - pins to that exact version
yt_dlp_version_channel = Env.get("YT_DLP_VERSION", "stable")

config :pinchflat,
  yt_dlp_version_channel: yt_dlp_version_channel

# Used to set the cron for the yt-dlp update worker. The reason for this is
# to avoid all instances of PF updating yt-dlp at the same time, which 1)\
# could result in rate limiting and 2) gives me time to react if an update
# breaks something
%{hour: current_hour, minute: current_minute} = DateTime.utc_now()

config :pinchflat, Oban,
  queues: [
    default: 10,
    fast_indexing: yt_dlp_worker_count,
    media_collection_indexing: yt_dlp_worker_count,
    media_fetching: yt_dlp_worker_count,
    remote_metadata: yt_dlp_worker_count,
    local_data: 8
  ],
  plugins: [
    # Keep finished jobs for 7 days for display in the UI (30 days bloated oban_jobs)
    {Oban.Plugins.Pruner, max_age: 7 * 24 * 60 * 60},
    # No Lifeline: jobs cut off by a restart are reset once at boot
    # (Boot.PreJobStartupTasks). OSS Lifeline re-ran any job older than its
    # timeout even while it was still running, which killed long indexes.
    {Oban.Plugins.Cron,
     crontab: [
       {"#{current_minute} #{current_hour} * * *", Pinchflat.YtDlp.UpdateWorker},
       {"0 1 * * *", Pinchflat.Downloading.MediaRetentionWorker},
       {"0 2 * * *", Pinchflat.Downloading.MediaQualityUpgradeWorker},
       {"0 3 * * *", Pinchflat.Discovery.ScanWorker},
       {"30 3 * * *", Pinchflat.Backups.AutomaticBackupWorker},
       {"0 4 * * *", Pinchflat.HousekeepingWorker},
       # Problems notification (disk space, token server); only sends when something changes
       {"*/30 * * * *", Pinchflat.Health.CheckWorker}
     ]}
  ]

if config_env() == :prod do
  # Various paths. These ones shouldn't be tweaked if running in Docker
  media_path = Env.path("MEDIA_PATH", "/downloads")
  config_path = Env.path("CONFIG_PATH", "/config")
  log_path = Env.path("LOG_PATH", Path.join([config_path, "logs", "pinchflat.log"]))
  metadata_path = Env.path("METADATA_PATH", Path.join([config_path, "metadata"]))
  extras_path = Env.path("EXTRAS_PATH", Path.join([config_path, "extras"]))
  tmpfile_path = Env.path("TMPFILE_PATH", Path.join([System.tmp_dir!(), "pinchflat", "data"]))
  backup_path = Env.path("BACKUP_PATH", "/backups")
  staging_path = Env.path("STAGING_PATH", "/downloads-staging")
  yt_dlp_plugin_path = Env.path("YT_DLP_PLUGIN_PATH", "/etc/yt-dlp/plugins")
  # This one can be changed if you want
  tz_data_path = Env.path("TZ_DATA_PATH", Path.join([extras_path, "elixir_tz_data"]))
  # For running PF as a podcast host on self-hosted environments
  expose_feed_endpoints = Env.on?("EXPOSE_FEED_ENDPOINTS")
  # For running PF in a subdirectory via a reverse proxy
  base_route_path = Env.get("BASE_ROUTE_PATH", "/")
  enable_ipv6 = Env.on?("ENABLE_IPV6")
  enable_prometheus = Env.on?("ENABLE_PROMETHEUS")

  config :logger, level: Env.explain_errors(&Env.log_level/0)

  config :pinchflat,
    yt_dlp_executable: System.find_executable("yt-dlp"),
    apprise_executable: System.find_executable("apprise"),
    media_directory: media_path,
    metadata_directory: metadata_path,
    extras_directory: extras_path,
    tmpfile_directory: tmpfile_path,
    backup_directory: backup_path,
    staging_directory: staging_path,
    yt_dlp_plugin_directory: yt_dlp_plugin_path,
    expose_feed_endpoints: expose_feed_endpoints,
    # This is configured in application.ex
    timezone: "UTC",
    log_path: log_path,
    base_route_path: base_route_path

  config :tzdata, :data_dir, tz_data_path

  config :pinchflat, Pinchflat.Repo,
    url: Env.explain_errors(&Env.database_url/0),
    pool_size: Env.explain_errors(fn -> Env.positive_integer("POOL_SIZE", 10) end),
    socket_options: if(enable_ipv6, do: [:inet6], else: [])

  config :pinchflat, Pinchflat.PromEx, disabled: !enable_prometheus

  config :pinchflat, PinchflatWeb.Endpoint,
    http: [
      ip: if(enable_ipv6, do: {0, 0, 0, 0, 0, 0, 0, 0}, else: {0, 0, 0, 0}),
      port: Env.explain_errors(fn -> Env.positive_integer("PORT", 4000) end)
    ],
    url: [path: base_route_path],
    secret_key_base: Env.secret_key_base(config_path)

  config :pinchflat, :logger, [
    {:handler, :file_log, :logger_std_h,
     %{
       config: %{
         type: :file,
         file: String.to_charlist(log_path),
         filesync_repeat_interval: 5000,
         file_check: 5000,
         max_no_files: 5,
         max_no_bytes: 10_000_000
       },
       formatter: Logger.Formatter.new()
     }}
  ]
end
