# Find eligible builder and runner images on Docker Hub. We use Ubuntu/Debian
# instead of Alpine to avoid DNS resolution issues in production.
ARG ELIXIR_VERSION=1.18.4
ARG OTP_VERSION=27.2.4
ARG DEBIAN_VERSION=bookworm-20250428-slim

ARG BUILDER_IMAGE="hexpm/elixir:${ELIXIR_VERSION}-erlang-${OTP_VERSION}-debian-${DEBIAN_VERSION}"
ARG RUNNER_IMAGE="debian:${DEBIAN_VERSION}"

FROM ${BUILDER_IMAGE} AS builder

ARG TARGETPLATFORM
RUN echo "Building for ${TARGETPLATFORM:?}"

# install build dependencies
# One failed download shouldn't fail the whole build
RUN echo 'Acquire::Retries "5";' > /etc/apt/apt.conf.d/80-retries

RUN apt-get update -y && \
    # System packages
    apt-get install -y \
      build-essential \
      git \
      curl && \
    # Node.js and Yarn
    curl -fsSL --retry 8 --retry-delay 20 --retry-all-errors https://deb.nodesource.com/setup_20.x -o nodesource_setup.sh && \
    bash nodesource_setup.sh && \
    apt-get install -y nodejs && \
    npm install -g yarn && \
    # Hex and Rebar
    mix local.hex --force && \
    mix local.rebar --force && \
    # FFmpeg (latest build that doesn't cause an illegal instruction error for some users - see #347)
    # yt-dlp's builds first, then BtbN's, which ffmpeg.org links to and yt-dlp's are made from.
    # Not releases/latest/download: for ten minutes a day, that's a release without these files
    export FFMPEG_FILE=$(case ${TARGETPLATFORM:-linux/amd64} in \
    "linux/amd64")   echo "ffmpeg-master-latest-linux64-gpl.tar.xz"   ;; \
    "linux/arm64")   echo "ffmpeg-master-latest-linuxarm64-gpl.tar.xz" ;; \
    *)               echo ""        ;; esac) && \
    for BUILDS in yt-dlp BtbN; do \
      curl -fL --retry 4 --retry-delay 15 --retry-all-errors --output /tmp/ffmpeg.tar.xz \
        "https://github.com/${BUILDS}/FFmpeg-Builds/releases/download/latest/${FFMPEG_FILE}" && \
      tar -xf /tmp/ffmpeg.tar.xz --strip-components=2 --no-anchored -C /usr/local/bin/ "ffmpeg" "ffprobe" && \
      break; \
    done && \
    # Cleanup
    apt-get clean && \
    rm -f /var/lib/apt/lists/*_*

# prepare build dir
WORKDIR /app

# set build ENV
ENV MIX_ENV="prod"
ENV ERL_FLAGS="+JPperf true"

# install mix dependencies
COPY mix.exs mix.lock ./
RUN mix deps.get --only $MIX_ENV && mkdir config

# copy compile-time config files before we compile dependencies
# to ensure any relevant config change will trigger the dependencies
# to be re-compiled.
COPY config/config.exs config/${MIX_ENV}.exs config/
RUN mix deps.compile

COPY priv priv
COPY lib lib
COPY assets assets

# Compile assets
RUN yarn --cwd assets install && mix assets.deploy && mix compile

# Changes to config/runtime.exs don't require recompiling the code
COPY config/runtime.exs config/

COPY rel rel
RUN mix release

## -- Token server, for ALL_IN_ONE --

# The Rust PO token server, the one the Windows edition uses too: one file that needs nothing
# else. Its image holds the program and the yt-dlp plugin that belongs to it, for amd64 and arm64.
FROM jim60105/bgutil-pot:v0.8.1@sha256:289d82576a24bb68bac6f19f499facc74b494f04eb499ae6fa51b27c77c64d31 AS token-server

## -- Release Stage --

FROM ${RUNNER_IMAGE}

ARG TARGETPLATFORM
ARG PORT=8945

COPY --from=builder ./usr/local/bin/ffmpeg /usr/bin/ffmpeg
COPY --from=builder ./usr/local/bin/ffprobe /usr/bin/ffprobe

# Add the official PostgreSQL APT repository so we can install postgresql-client-16
# to match the postgres:16 sidecar container. Debian Bookworm only ships client-15.
# One failed download shouldn't fail the whole build
RUN echo 'Acquire::Retries "5";' > /etc/apt/apt.conf.d/80-retries

RUN apt-get update -y && \
    apt-get install -y curl gnupg && \
    curl -fsSL https://www.postgresql.org/media/keys/ACCC4CF8.asc \
      | gpg --dearmor -o /usr/share/keyrings/postgresql-keyring.gpg && \
    echo "deb [signed-by=/usr/share/keyrings/postgresql-keyring.gpg] https://apt.postgresql.org/pub/repos/apt bookworm-pgdg main" \
      > /etc/apt/sources.list.d/postgresql.list && \
    apt-get clean && rm -rf /var/lib/apt/lists/*

RUN apt-get update -y && \
    # System packages
    apt-get install -y \
      libstdc++6 \
      openssl \
      libncurses5 \
      locales \
      ca-certificates \
      python3-mutagen \
      curl \
      zip \
      openssh-client \
      nano \
      python3 \
      pipx \
      jq \
      # unzip is needed for Deno
      unzip \
      procps \
      # postgresql-client-16 provides pg_dump matching the postgres:16 sidecar
      postgresql-client-16 && \
    # Install Deno - required for YouTube downloads (See yt-dlp#14404)
    curl -fsSL https://deno.land/install.sh | DENO_INSTALL=/usr/local sh -s -- -y --no-modify-path && \
    # Apprise
    export PIPX_HOME=/opt/pipx && \
    export PIPX_BIN_DIR=/usr/local/bin && \
    pipx install apprise && \
    # yt-dlp
    export YT_DLP_DOWNLOAD=$(case ${TARGETPLATFORM:-linux/amd64} in \
    "linux/amd64")   echo "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_linux"   ;; \
    "linux/arm64")   echo "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_linux_aarch64" ;; \
    *)               echo "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_linux"        ;; esac) && \
    curl -fL --retry 8 --retry-delay 20 --retry-all-errors ${YT_DLP_DOWNLOAD} -o /usr/local/bin/yt-dlp && \
    chmod a+rx /usr/local/bin/yt-dlp && \
    yt-dlp -U && \
    # Set the locale
    sed -i '/en_US.UTF-8/s/^# //g' /etc/locale.gen && locale-gen && \
    # Clean up
    apt-get clean && \
    rm -rf /var/lib/apt/lists/*

# For ALL_IN_ONE (see rel/overlays/bin/docker_start): the Postgres server itself, which is only
# started then, and libnss-wrapper to make a database as a user this image has no name for.
# Debian would otherwise make and start a database of its own in /var/lib/postgresql.
RUN mkdir -p /etc/postgresql-common && \
    echo "create_main_cluster = false" > /etc/postgresql-common/createcluster.conf && \
    apt-get update -y && \
    apt-get install -y --no-install-recommends postgresql-16 libnss-wrapper && \
    apt-get clean && \
    rm -rf /var/lib/apt/lists/*

# More locale setup
ENV LANG=en_US.UTF-8
ENV LANGUAGE=en_US:en
ENV LC_ALL=en_US.UTF-8

WORKDIR "/app"

# Set up data volumes
RUN mkdir -p /config /downloads /backups /etc/elixir_tzdata_data /etc/yt-dlp/plugins && \ 
  chmod ugo+rw /etc/elixir_tzdata_data /etc/yt-dlp /etc/yt-dlp/plugins /usr/local/bin /usr/local/bin/yt-dlp /backups

# The bgutil yt-dlp plugin, the half that asks the bgutil-provider container for PO tokens.
# Without it that container can pass its own test while yt-dlp never requests a token.
# Keep the version the same as the bgutil-provider image tag in the compose files.
#
# Leave it zipped: yt-dlp loads plugin zips directly, and unzipping this one straight into
# the plugin folder gives a layout yt-dlp ignores without an error. The last command fails
# the build if yt-dlp doesn't list the plugin.
ARG BGUTIL_PLUGIN_VERSION=1.3.1
ARG BGUTIL_PLUGIN_SHA256=b8ceec7f76143da172aaf5ebeec0c2d218e5680c063b931586bca48567069b38
RUN curl -fL "https://github.com/Brainicism/bgutil-ytdlp-pot-provider/releases/download/${BGUTIL_PLUGIN_VERSION}/bgutil-ytdlp-pot-provider.zip" \
      -o /etc/yt-dlp/plugins/bgutil-ytdlp-pot-provider.zip && \
    echo "${BGUTIL_PLUGIN_SHA256}  /etc/yt-dlp/plugins/bgutil-ytdlp-pot-provider.zip" | sha256sum -c - && \
    chmod ugo+r /etc/yt-dlp/plugins/bgutil-ytdlp-pot-provider.zip && \
    yt-dlp -v --plugin-dirs /etc/yt-dlp/plugins 2>&1 | grep "Plugin directories: .*bgutil-ytdlp-pot-provider.zip"

# For ALL_IN_ONE: the token server and the plugin that belongs to it. yt-dlp always loads what's
# in /etc/yt-dlp/plugins, and two bgutil plugins there would get in each other's way, so this one
# waits outside and docker_start swaps it in. A plugin that isn't zipped has to sit one folder down.
COPY --from=token-server /bgutil-pot /usr/local/bin/bgutil-pot
COPY --from=token-server /client /usr/local/share/pinchfork/yt-dlp-plugins/bgutil-ytdlp-pot-provider-rs
RUN chmod -R ugo+rX /usr/local/share/pinchfork && \
    bgutil-pot --version && \
    yt-dlp -v --plugin-dirs /usr/local/share/pinchfork/yt-dlp-plugins 2>&1 | grep "Plugin directories: .*bgutil-ytdlp-pot-provider-rs"

# set runner ENV
ENV MIX_ENV="prod"
ENV PORT=${PORT}
ENV RUN_CONTEXT="selfhosted"
ENV UMASK=022
EXPOSE ${PORT}

# Only copy the final release from the build stage
COPY --from=builder /app/_build/${MIX_ENV}/rel/pinchflat ./

# The first start with ALL_IN_ONE also makes the database, which takes longer than 15 seconds
HEALTHCHECK --interval=30s --start-period=60s \
  CMD curl --fail http://localhost:${PORT}/healthcheck || exit 1

# Start the app
CMD ["/app/bin/docker_start"]
