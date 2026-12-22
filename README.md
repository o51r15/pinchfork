<div align="center">

<img src="priv/static/images/pinchfork-logo.png" alt="Pinchfork" width="420">

</div>

A self-hosted YouTube media manager: it downloads channels and playlists on a schedule, organizes them for Plex, Jellyfin or Kodi, and gives you a library to browse.

Pinchfork is a PostgreSQL-based fork of [Pinchflat](https://github.com/kieraneglin/pinchflat). Pinchflat's development paused in September 2025, and this fork has carried on since, with a new UI, channel discovery, backup and restore in the app, and a lot of reliability work. [Fork Changes](https://github.com/o51r15/pinchfork/wiki/Fork-Changes) on the wiki lists the differences.

[![Latest release](https://img.shields.io/github/v/release/o51r15/pinchfork?color=purple)](https://github.com/o51r15/pinchfork/releases)
[![License: AGPL-3.0](https://img.shields.io/badge/license-AGPL--3.0-ee512b.svg)](LICENSE)

![Pinchfork's Sources page: a grid of channel posters with download progress](docs/screenshots/sources.png)

## What it does

You set up a source for a channel or playlist, with rules for what to download and where to put it. Pinchfork checks it on a schedule with [yt-dlp](https://github.com/yt-dlp/yt-dlp), downloads what's new, and names the files so a media server picks them up, or you can watch them in the app.

It's built for keeping a library going rather than grabbing one video: it can re-download for better quality, delete old videos after a while, and keep track of what failed and why.

## Features

- Light and dark themes, a poster grid of sources with fanart banners, episode lists grouped by year, an Activity page, and a setup guide on first run
- Its own sign-in. Feeds can stay open or use basic auth
- Channel discovery: suggestions for new channels based on the ones you have, with a daily scan
- PostgreSQL in place of SQLite, so background jobs don't trip over each other
- Backups made, downloaded, uploaded and restored from System › Backup. Running jobs are paused during a restore and picked up again after
- Notifications through Apprise (Pushover, Discord, Telegram, ntfy, email and 80 more), with an on/off switch and a test button for each event: new videos, downloads finished or failed, sources added or removed, and problems such as a full disk
- A default yt-dlp video client for every source in Settings › YouTube Access, overridable per source
- Naming templates for where and how files are stored, with support for Plex, Jellyfin and Kodi
- RSS feeds, so a podcast app can play a source
- A source's name and description can be edited and locked, and you can upload your own poster
- Public and members-only videos switched on or off separately
- Separate rules for Shorts and livestreams
- Periodic re-downloads for quality upgrades, and optional deletion of old videos
- Cookies for private playlists and members-only videos, and a bgutil PO token sidecar for YouTube access
- SponsorBlock, to skip or cut sponsor segments
- Any yt-dlp option per source, and scripts that run on download events (alpha)

## Screenshots

A source's page, with its downloads grouped by year:

![A channel's page in Pinchfork, showing its banner, download counts and episode list](docs/screenshots/source-page.png)

Adding a source looks the link up before you save it:

![The Add source page, showing a channel found from its link](docs/screenshots/add-source.png)

## Quick start

### Docker Compose

```bash
# 1. Get the annotated compose file
mkdir -p ~/pinchfork
curl -o ~/pinchfork/docker-compose.yml \
  https://raw.githubusercontent.com/o51r15/pinchfork/HEAD/docker-compose.sample.yml

# 2. Set your paths, and change the Postgres password in both marked places
nano ~/pinchfork/docker-compose.yml

# 3. Start it
docker compose -f ~/pinchfork/docker-compose.yml up -d
```

Open **http://localhost:8945**. The first visit walks you through creating your account, checking storage and YouTube access, and adding your first media profile and source.

Migrations run on startup. The stack includes Postgres 16 and the bgutil PO token provider.

To update: `docker compose pull && docker compose up -d`

### Compose file

This is [`docker-compose.sample.yml`](docker-compose.sample.yml) without its comments:

```yaml
services:
  bgutil-provider:
    container_name: bgutil-provider
    image: brainicism/bgutil-ytdlp-pot-provider:1.3.1
    restart: unless-stopped

  pinchfork-db:
    container_name: pinchfork-db
    image: postgres:16-alpine
    restart: unless-stopped
    environment:
      POSTGRES_USER: pinchflat
      POSTGRES_PASSWORD: changeme
      POSTGRES_DB: pinchflat
    volumes:
      - pinchfork_pgdata:/var/lib/postgresql/data
    healthcheck:
      test: ['CMD-SHELL', 'pg_isready -U pinchflat']
      interval: 10s
      timeout: 5s
      retries: 5

  pinchfork:
    container_name: pinchfork
    image: ghcr.io/o51r15/pinchfork:latest
    restart: unless-stopped
    depends_on:
      pinchfork-db:
        condition: service_healthy
      bgutil-provider:
        condition: service_started
    environment:
      - TZ=America/New_York
      - DATABASE_URL=ecto://pinchflat:changeme@pinchfork-db/pinchflat
      - POOL_SIZE=10
    ports:
      - '8945:8945'
    volumes:
      - /path/to/config:/config
      - /path/to/downloads:/downloads
      - /path/to/backups:/backups

volumes:
  pinchfork_pgdata:
```

The Postgres user and database are still called `pinchflat`, from upstream. Don't rename them.

## Backup and restore

System › Backup makes a compressed database backup in `/backups`. Map that to a folder on the host, as above, or backups are lost when the container is recreated. The same page downloads, deletes, uploads and restores them.

A restore checks that the file is a complete Pinchfork backup and isn't from a newer version, makes a safety backup, pauses the queues and cancels running jobs, replaces the database in one transaction, runs migrations, and restarts the app. If anything fails, nothing changes and the cancelled jobs are put back. The page also shows the equivalent commands if you'd rather do it by hand. Your downloaded videos aren't part of the backup.

## Configuration

Most settings are in the app, under Settings. These are the environment variables:

| Variable                    | Required | Default  | What it does                                                        |
| --------------------------- | -------- | -------- | ------------------------------------------------------------------- |
| `DATABASE_URL`              | **Yes**  |          | Postgres connection string: `ecto://user:pass@host/db`              |
| `TZ`                        | No       | `UTC`    | Time zone, in IANA format                                           |
| `POOL_SIZE`                 | No       | `10`     | Postgres connection pool size                                       |
| `LOG_LEVEL`                 | No       | `info`   | `debug` or `info`                                                   |
| `UMASK`                     | No       | `022`    | Unraid users may want `000`                                         |
| `LOCALTEMP`                 | No       | off      | `true` stages downloads on a local disk, for network-mounted media  |
| `BASIC_AUTH_USERNAME`       | No       |          | Password-protects feeds. Needs the password as well                 |
| `BASIC_AUTH_PASSWORD`       | No       |          | Password-protects feeds. Needs the username as well                 |
| `EXPOSE_FEED_ENDPOINTS`     | No       | `false`  | Lets feeds open without a password                                  |
| `ENABLE_IPV6`               | No       | `false`  | Any non-blank value turns it on                                     |
| `BASE_ROUTE_PATH`           | No       | `/`      | Base path when a reverse proxy serves it from a subdirectory        |
| `YT_DLP_WORKER_CONCURRENCY` | No       | `2`      | yt-dlp workers per queue. Set it to `1` if YouTube limits your IP   |
| `YT_DLP_VERSION`            | No       | `stable` | `stable`, `nightly`, `master`, `pinned`/`none`, or a version number |
| `ENABLE_PROMETHEUS`         | No       | `false`  | Any non-blank value turns it on                                     |

[Configuration Differences](https://github.com/o51r15/pinchfork/wiki/Configuration-Differences) on the wiki covers the variables added and removed since upstream, and how background jobs behave differently.

If you run it behind a reverse proxy, make sure the proxy passes websockets through. The UI updates over them.

## Documentation

- **[Fork Changes](https://github.com/o51r15/pinchfork/wiki/Fork-Changes)**: everything that's different from upstream
- **[Installation](https://github.com/o51r15/pinchfork/wiki/Installation)** and **[Backup and Restore](https://github.com/o51r15/pinchfork/wiki/Backup-and-Restore)**
- **[Discovery](https://github.com/o51r15/pinchfork/wiki/Discovery)**: how channel suggestions work
- **[YouTube Cookies](https://github.com/o51r15/pinchfork/wiki/YouTube-Cookies)** and **[SABR Bypass and PO Tokens](https://github.com/o51r15/pinchfork/wiki/SABR-Bypass-and-PO-Tokens)**: keeping YouTube downloads working
- **[FAQ](https://github.com/o51r15/pinchfork/wiki/FAQ)**
- **[Roadmap](https://github.com/o51r15/pinchfork/wiki/Roadmap)**: what's planned next, and known bugs

The [wiki](https://github.com/o51r15/pinchfork/wiki) has the rest, including notifications, RSS feeds, lifecycle scripts and Prometheus.

## Requirements

- A Docker host with Docker Compose
- About 1 GB of RAM for the app and Postgres
- Room for the videos you download

## Related projects

More tools for Plex, Sonarr, Radarr and home servers are on [projects.sickbot.org](https://projects.sickbot.org/).

## Contributors

[ddacunha](https://github.com/ddacunha) wrote the Oban Lifeline plugin, yt-dlp version management, queue diagnostics and the YouTube API key test. They were opened as pull requests to upstream and are included here with credit.

## License

[AGPL-3.0](LICENSE). Pinchflat is by [kieraneglin](https://github.com/kieraneglin).
