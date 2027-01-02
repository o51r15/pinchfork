<div align="center">

<img src="priv/static/images/pinchfork-logo.png" alt="Pinchfork" width="420">

</div>

A self-hosted YouTube media manager: it downloads channels and playlists on a schedule, organizes them for Plex, Jellyfin or Kodi, and gives you a library to browse.

Pinchfork is a PostgreSQL-based fork of [Pinchflat](https://github.com/kieraneglin/pinchflat). Pinchflat's development paused in September 2025, and this fork has carried on since, with a new UI, channel discovery, backup and restore in the app, and a lot of reliability work. [Fork Changes](https://github.com/o51r15/pinchfork/wiki/Fork-Changes) on the wiki lists the differences.

[![Latest release](https://img.shields.io/github/v/release/o51r15/pinchfork?color=purple)](https://github.com/o51r15/pinchfork/releases)
[![License: AGPL-3.0](https://img.shields.io/badge/license-AGPL--3.0-ee512b.svg)](LICENSE)

![Pinchfork's Sources page: a grid of channel posters with download progress](docs/screenshots/sources.png)

## Development

New features and fixes go into the `:dev` image first. [Development on the wiki](https://github.com/o51r15/pinchfork/wiki/Development) has the details of what's in `:dev` and not in a release yet, and how to try it. The rest of this page describes the latest release.

## What it does

You set up a source for a channel or playlist, with rules for what to download and where to put it. Pinchfork checks it on a schedule with [yt-dlp](https://github.com/yt-dlp/yt-dlp), downloads what's new, and names the files so a media server picks them up, or you can watch them in the app.

It's built for keeping a library going rather than grabbing one video: it can re-download for better quality, delete old videos after a while, and keep track of what failed and why.

## Features

- Light and dark themes, a poster grid of sources with fanart banners, video lists grouped by year, an Activity page, and a setup guide on first run
- Its own sign-in. Feeds can stay open or use basic auth
- Channel discovery: suggestions for new channels based on the ones you have, with a daily scan
- PostgreSQL in place of SQLite, so background jobs don't trip over each other
- Automatic backups every night, and downloading, uploading and restoring them from the app
- Notifications through Apprise (Pushover, Discord, Telegram, ntfy, email and 80 more), with an on/off switch and a test button for each event: new videos, downloads finished or failed, sources added or removed, and problems such as a full disk
- A default yt-dlp video client for every source in Settings › YouTube Access, overridable per source
- Naming templates for where and how files are stored, with support for Plex, Jellyfin and Kodi
- RSS feeds, so a podcast app can play a source
- Filters by title and length, and a start date, for each source
- A source's name and description can be edited and locked, and you can upload your own poster
- Public and members-only videos switched on or off separately
- Separate rules for Shorts and livestreams
- Periodic re-downloads for quality upgrades, and optional deletion of old videos
- Cookies for private playlists and members-only videos, and an optional token server for videos YouTube makes difficult
- SponsorBlock, to skip or cut sponsor segments
- Any yt-dlp option per source, and scripts that run on download events (alpha)

## Screenshots

A source's page, with its videos grouped by year:

![A channel's page in Pinchfork, showing its banner, download counts and video list](docs/screenshots/source-page.png)

Adding a source goes step by step. Type a name or paste a link, and it shows what it found:

![The first step of adding a source, showing a channel found from its name](docs/screenshots/add-source.png)

## Install

You need [Docker](https://docs.docker.com/get-started/get-docker/). On Windows and Mac that's Docker Desktop; start it before you go on.

1. Make a new folder for Pinchfork.
2. Save [this file](https://raw.githubusercontent.com/o51r15/pinchfork/HEAD/docker-compose.sample.yml) in it, with the name `docker-compose.yml`.
3. Open a terminal in that folder and run:

   ```bash
   docker compose up -d
   ```

4. Open **http://localhost:8945** in your browser. If Pinchfork runs on another computer, use that computer's address instead of `localhost`.

A short setup guide takes it from there: you make up a username and password, pick a quality, and add your first channel. You don't have to edit the file. Videos end up in a `downloads` folder next to it.

On a Linux server, steps 1 to 3 are:

```bash
mkdir pinchfork && cd pinchfork
curl -fsSL -o docker-compose.yml https://raw.githubusercontent.com/o51r15/pinchfork/HEAD/docker-compose.sample.yml
docker compose up -d
```

### Simple install: one container

If you'd rather run a single container with no compose file, which is also how Unraid installs it, one command does it. The database and the token server run inside Pinchfork's own container, so there is nothing else to set up:

```bash
docker run -d --name pinchfork -p 8945:8945 \
  -e ALL_IN_ONE=true -e PUID=1000 -e PGID=1000 -e TZ=America/New_York \
  -v /path/to/config:/config \
  -v /path/to/videos:/downloads \
  ghcr.io/o51r15/pinchfork:dev
```

Then open **http://localhost:8945**. Settings and the database go in the config folder, videos in the other one. On Unraid, use `99` and `100` for `PUID` and `PGID`.

This is new and in the `:dev` image for now; it moves to `:latest` with the next release. [One container on the wiki](https://github.com/o51r15/pinchfork/wiki/Development#one-container) has the details. Don't add `ALL_IN_ONE` to an install made with the compose file above: that one keeps its database in a container of its own.

### Saving videos somewhere else, and other choices

Make a text file called `.env` next to `docker-compose.yml`, with only the lines you want:

```
DOWNLOADS=/path/to/your/videos
TZ=America/New_York
PORT=8945
PUID=1000
PGID=1000
```

`TZ` is your [time zone](https://en.wikipedia.org/wiki/List_of_tz_database_time_zones). `PUID` and `PGID` are the user and group that own the files; on Linux, the `id` command shows yours. Run `docker compose up -d` again afterwards.

If the videos go to a NAS or another computer, also read [Local Temp Staging](https://github.com/o51r15/pinchfork/wiki/Local-Temp-Staging).

### Updating

In the same folder:

```bash
docker compose pull
docker compose up -d
```

Pinchfork backs up its database before an update changes it.

### If it doesn't start

`docker compose logs pinchfork` shows what's wrong, in plain words. If something else already uses port 8945, set another `PORT`.

## Backup and restore

Pinchfork backs up its database every night and before every update, and keeps the last ten of each. They're in the `backups` folder. System › Backup makes one on the spot, and downloads, deletes, uploads and restores them.

A restore checks that the file is a complete Pinchfork backup and isn't from a newer version, makes a safety backup, pauses the queues and cancels running jobs, replaces the database in one transaction, runs migrations, and restarts the app. If anything fails, nothing changes and the cancelled jobs are put back. The page also shows the equivalent commands if you'd rather do it by hand. Your downloaded videos aren't part of the backup.

## Configuration

Most settings are in the app, under Settings. The rest are environment variables in the compose file. None of them need changing for a normal install:

| Variable                                     | Default                                          | What it does                                                                              |
| -------------------------------------------- | ------------------------------------------------ | ----------------------------------------------------------------------------------------- |
| `DB_PASSWORD`                                |                                                  | The database password. This or `DATABASE_URL` is required                                 |
| `DB_HOST`, `DB_PORT`, `DB_USER`, `DB_NAME`   | `pinchfork-db`, `5432`, `pinchflat`, `pinchflat` | Where the database is, if it's not the one from the example file                          |
| `DATABASE_URL`                               |                                                  | All of the above in one: `ecto://user:password@host/name`                                 |
| `TZ`                                         | `UTC`                                            | Your time zone                                                                            |
| `PUID`, `PGID`                               |                                                  | The user and group Pinchfork runs as and that own its files. Without them it runs as root |
| `UMASK`                                      | `022`                                            | Permissions of new files. `000` lets everyone change them                                 |
| `LOCALTEMP`                                  | off                                              | `true` puts videos together on a local disk first, for downloads on a NAS                 |
| `POT_PROVIDER_URL`                           | `http://bgutil-provider:4416`                    | Where the token server is, if you run one                                                 |
| `YT_DLP_WORKER_CONCURRENCY`                  | `2`                                              | How many downloads and checks run at once. Set it to `1` if YouTube limits you            |
| `YT_DLP_VERSION`                             | `stable`                                         | `stable`, `nightly`, `master`, `pinned` (never update) or a version number                |
| `BASIC_AUTH_USERNAME`, `BASIC_AUTH_PASSWORD` |                                                  | A password for podcast feeds. Signing in to Pinchfork itself is separate                  |
| `EXPOSE_FEED_ENDPOINTS`                      | off                                              | `true` opens feeds without that password                                                  |
| `BASE_ROUTE_PATH`                            | `/`                                              | The path, when a reverse proxy serves Pinchfork from a subfolder                          |
| `POOL_SIZE`                                  | `10`                                             | Database connections                                                                      |
| `LOG_LEVEL`                                  | `info`                                           | `debug` for more detail                                                                   |
| `ENABLE_IPV6`                                | off                                              | `true` turns it on                                                                        |
| `ENABLE_PROMETHEUS`                          | off                                              | `true` turns on metrics                                                                   |

Leaving one empty is the same as leaving it out.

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

- Docker with Docker Compose, on a 64-bit PC, server or NAS
- About 1 GB of free memory
- Room for the videos you download

Moving an existing Pinchflat library over isn't possible yet: Pinchfork starts with an empty one.

## Help and bug reports

- Something broken, or an idea? [Open an issue](https://github.com/o51r15/pinchfork/issues). System › Status has a button that copies the details to include.
- A security problem? [Report it privately](SECURITY.md), not in an issue.
- A question? Ask in [Discussions](https://github.com/o51r15/pinchfork/discussions). The [FAQ](https://github.com/o51r15/pinchfork/wiki/FAQ) might have it already.

## Related projects

More tools for Plex, Sonarr, Radarr and home servers are on [projects.sickbot.org](https://projects.sickbot.org/).

## Contributors

[ddacunha](https://github.com/ddacunha) wrote the Oban Lifeline plugin, yt-dlp version management, queue diagnostics and the YouTube API key test. They were opened as pull requests to upstream and are included here with credit.

## License

[AGPL-3.0](LICENSE). Pinchflat is by [kieraneglin](https://github.com/kieraneglin).
