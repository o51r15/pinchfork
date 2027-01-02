#!/usr/bin/env bash
# Starts the real image the way Unraid's app store does: one container with ALL_IN_ONE=true,
# no database or token server beside it, folders that belong to nobody:users (99:100), the
# variables Unraid adds by itself and a few boxes left blank. Then it does what happens to a
# container over its life: a stop within Docker's 10 seconds, a power cut, a "fix permissions"
# tool run over the config folder, and an update.
#
#   tooling/all_in_one_test.sh pinchfork:test
#
# Uses its own names and port, so it doesn't get in the way of a Pinchfork that's running.
set -euo pipefail

IMAGE="${1:?usage: tooling/all_in_one_test.sh IMAGE}"
ID="pf-all-in-one-$$"
PORT="${PORT:-8978}"
FOLDER="$(mktemp -d)"

cleanup() {
  status=$?
  if [ "$status" -ne 0 ]; then
    echo "--- FAILED. Last lines from the container:"
    docker logs --tail 80 "$ID" 2>&1 || true
  fi
  docker rm -fv "$ID" >/dev/null 2>&1 || true
  # The files belong to 99:100, so let a container clear them
  docker run --rm -v "$FOLDER:/folder" "$IMAGE" sh -c 'rm -rf /folder/*' >/dev/null 2>&1 || true
  rmdir "$FOLDER" 2>/dev/null || true
  exit "$status"
}
trap cleanup EXIT

as_root() { docker run --rm -v "$FOLDER:/folder" "$IMAGE" sh -c "$1"; }

# Like the Docker page in Unraid: the app's folder under appdata and a share for the videos
as_root 'mkdir -p /folder/appdata /folder/videos && chown -R 99:100 /folder && chmod 777 /folder/appdata /folder/videos'

run() {
  docker rm -f "$ID" >/dev/null 2>&1 || true
  docker run -d --name "$ID" -p "$PORT:8945" \
    -e TZ="America/New_York" -e HOST_OS="Unraid" -e HOST_HOSTNAME="Tower" -e HOST_CONTAINERNAME="pinchfork" \
    -e PUID=99 -e PGID=100 -e UMASK=022 \
    -v "$FOLDER/appdata:/config" -v "$FOLDER/videos:/downloads" "$@" "$IMAGE" >/dev/null
}

wait_healthy() {
  for _ in $(seq 1 90); do
    if curl -fsS -o /dev/null "http://localhost:$PORT/healthcheck" 2>/dev/null; then return 0; fi
    [ "$(docker inspect -f '{{.State.Running}}' "$ID")" = "true" ] || break
    sleep 2
  done
  echo "The app didn't answer"
  return 1
}

sql() {
  docker exec -u 99 "$ID" sh -c \
    "PGPASSWORD=\$(cat /config/database_password) psql -h 127.0.0.1 -U pinchflat -d pinchflat -v ON_ERROR_STOP=1 -Atqc \"$1\""
}

refuses() {
  code="$(timeout 120 docker wait "$ID")" || { echo "It kept running"; exit 1; }
  [ "$code" -ne 0 ]
  output="$(docker logs "$ID" 2>&1)"
  grep -qF "Pinchfork can't start." <<<"$output" && grep -qF "$1" <<<"$output"
}

# An empty box in Unraid's form still passes the variable along, blank
run -e ALL_IN_ONE=true -e DB_HOST= -e DATABASE_URL= -e DB_PASSWORD= -e DB_PORT= -e POT_PROVIDER_URL= -e BACKUP_PATH= -e POOL_SIZE=
wait_healthy
grep -q "Welcome to Pinchfork" <<<"$(curl -fsSL "http://localhost:$PORT/")"
echo "ok: one container starts by itself and shows the first-run page"

[ -z "$(docker exec "$ID" ps -eo user= | grep -vx '99' | grep -v root || true)" ]
[ "$(docker exec "$ID" ps -o user= -p 1 | tr -d ' ')" = "99" ]
[ -z "$(as_root 'find /folder/appdata ! -user 99')" ]
[ "$(as_root 'stat -c %a /folder/appdata/postgres /folder/appdata/database_password' | tr '\n' ' ')" = "700 600 " ]
echo "ok: everything runs as 99:100 and owns its files; the database folder is private"

docker exec "$ID" curl -fsS -m 5 http://127.0.0.1:4416/ping | grep -q '"version"'
# From another container neither can be reached: the database and the token server are private
address="$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$ID")"
docker run --rm "$IMAGE" curl -fsS -m 5 -o /dev/null "http://$address:8945/healthcheck"
! docker run --rm "$IMAGE" curl -fsS -m 5 -o /dev/null "http://$address:4416/ping" 2>/dev/null
! docker run --rm "$IMAGE" pg_isready -q -t 5 -h "$address" -p 5432 -U pinchflat
for _ in $(seq 1 10); do
  plugins="$(docker exec -u 99 "$ID" yt-dlp -v --plugin-dirs /etc/yt-dlp/plugins 2>&1 | grep "Plugin directories" || true)"
  if grep -q "bgutil-ytdlp-pot-provider-rs" <<<"$plugins"; then break; fi
  sleep 3
done
grep -q "bgutil-ytdlp-pot-provider-rs" <<<"$plugins" || { echo "$plugins"; exit 1; }
# The plugin for the bgutil-provider container would clash with this one
! grep -q "bgutil-ytdlp-pot-provider.zip" <<<"$plugins" || { echo "$plugins"; exit 1; }
echo "ok: the token server answers and yt-dlp loads its plugin, and only that one"

# A real token needs YouTube to answer, which it doesn't always do for a build machine. Said, not failed on.
if docker exec "$ID" curl -fsS -m 60 -X POST -H "Content-Type: application/json" -d '{}' http://127.0.0.1:4416/get_pot 2>/dev/null |
  grep -q '"poToken"'; then
  echo "ok: the token server got a real token from YouTube"
else
  echo "note: no real token this time (YouTube didn't give one to this machine)"
fi

docker exec -u 99 "$ID" /app/bin/pinchflat rpc '{:ok, _} = Pinchflat.Backups.create_backup(:manual)' >/dev/null
[ -n "$(as_root 'ls /folder/appdata/backups/*.sql.gz')" ]
echo "ok: a backup from the app lands in the config folder when /backups isn't connected"

sql "CREATE TABLE all_in_one_test (x int); INSERT INTO all_in_one_test VALUES (42)"

started=$(date +%s)
docker stop -t 10 "$ID" >/dev/null
took=$(($(date +%s) - started))
[ "$took" -lt 9 ] || { echo "Stopping took $took seconds"; exit 1; }
[ "$(docker inspect -f '{{.State.ExitCode}}' "$ID")" = "0" ]
docker logs "$ID" 2>&1 | tail -n 5 | grep -q "database system is shut down"
[ -z "$(as_root 'ls /folder/appdata/postgres/postmaster.pid 2>/dev/null')" ]
echo "ok: stops in $took seconds, and the database is closed properly before it does"

docker start "$ID" >/dev/null
wait_healthy
[ "$(sql 'SELECT x FROM all_in_one_test')" = "42" ]
echo "ok: starts again with what was in the database"

# A power cut: nothing gets the chance to close, and the database's lock file stays behind
docker kill -s KILL "$ID" >/dev/null
[ -n "$(as_root 'ls /folder/appdata/postgres/postmaster.pid')" ]
docker start "$ID" >/dev/null
wait_healthy
[ "$(sql 'SELECT x FROM all_in_one_test')" = "42" ]
echo "ok: comes back by itself after being cut off"

# Unraid's New Permissions and tools like it make everything readable and writable for everyone
docker stop "$ID" >/dev/null
as_root 'chown -R 99:100 /folder/appdata && chmod -R a+rwX /folder/appdata'
# An update: the old container is thrown away and a new one made on the same folders
run -e ALL_IN_ONE=true
wait_healthy
[ "$(sql 'SELECT x FROM all_in_one_test')" = "42" ]
echo "ok: survives an update and a permissions tool run over its folder"

run
refuses "only works with ALL_IN_ONE=true"
echo "ok: without ALL_IN_ONE it says what's missing, and doesn't start on an empty database"

run -e ALL_IN_ONE=true -e DB_HOST=pinchfork-db
refuses "points at another one"
echo "ok: ALL_IN_ONE together with another database is explained"
