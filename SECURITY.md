# Security

## Reporting a problem

Found a way to get into Pinchfork, or to make it do or show something it shouldn't? Please [report it privately](https://github.com/o51r15/pinchfork/security/advisories/new) instead of opening an issue. Only the maintainer can read it there.

It helps to include:

- the version (System › Status) and how you run Pinchfork
- what someone could do with it
- the steps to make it happen

Leave out passwords, cookies and API keys. If the problem isn't sensitive, a [normal issue](https://github.com/o51r15/pinchfork/issues/new/choose) is fine.

Pinchfork is a hobby project by one person. Reports are read and taken seriously, but there is no guaranteed answer time and no bug bounty. Once a fix is out, the problem is described in the release notes, with credit to you if you want it.

A problem in yt-dlp, ffmpeg, Apprise or another program that Pinchfork uses belongs with that project. Do report it here too if Pinchfork uses it in an unsafe way or ships an old version.

## Supported versions

Only the [latest release](https://github.com/o51r15/pinchfork/releases/latest) gets fixes. There are no fixes for older versions, so update first and check whether the problem is still there.

## Running it safely

Pinchfork is made for your own network.

- **Don't open its port to the internet.** To reach it from outside, use a VPN, or a reverse proxy with HTTPS. Pinchfork itself speaks plain HTTP.
- **Create your account right after installing.** Until there is one, whoever opens the page first can create it.
- **Podcast feeds don't need a sign-in,** because podcast apps can't do that. Anyone who has a feed's address can play its videos, unless you set `BASIC_AUTH_USERNAME` and `BASIC_AUTH_PASSWORD`.
- **`/metrics` has no password.** It's off unless you turn on `ENABLE_PROMETHEUS`.
- **Don't open the database's port.** In the sample compose file only Pinchfork can reach the database. Keep it that way.
- **Keep the config folder and backups private.** They can hold your YouTube cookies, API key, notification addresses and the key that signs your session. Anyone with your cookies can use your YouTube account.
- **Read a log before you post it.** It has video titles, addresses and folder names in it, and after some errors it can contain your YouTube API key.
