#!/usr/bin/env bash
# Starts the real image next to an empty Postgres and checks what the unit tests can't:
# it boots, migrates, serves the first-run page, survives a restart, and still has the
# tools it needs. Extra arguments go to `docker run`, so odd settings can be tried too:
#
#   tooling/smoke_test.sh pinchfork:test
#   tooling/smoke_test.sh pinchfork:test -e POOL_SIZE= -e LOG_LEVEL=
#
# With EXPECT_STOP set, the app is supposed to refuse to start and say so in those words:
#
#   EXPECT_STOP="has to be a whole number" tooling/smoke_test.sh pinchfork:test -e POOL_SIZE=ten
set -euo pipefail

IMAGE="${1:?usage: tooling/smoke_test.sh IMAGE [docker run options]}"
shift
ID="pf-smoke-$$"
DB_URL="${DATABASE_URL_OVERRIDE:-ecto://pinchflat:smoke@${ID}-db/pinchflat}"

cleanup() {
  status=$?
  if [ "$status" -ne 0 ]; then
    echo "--- FAILED. Last lines from the app:"
    docker logs --tail 60 "$ID" 2>&1 || true
  fi
  docker rm -fv "$ID" "$ID-db" >/dev/null 2>&1 || true
  docker network rm "$ID" >/dev/null 2>&1 || true
  exit "$status"
}
trap cleanup EXIT

wait_healthy() {
  for _ in $(seq 1 60); do
    if docker exec "$ID" curl -fsS -o /dev/null http://localhost:8945/healthcheck 2>/dev/null; then return 0; fi
    sleep 2
  done
  echo "The app didn't answer within 2 minutes"
  return 1
}

docker network create "$ID" >/dev/null
docker run -d --name "$ID-db" --network "$ID" --network-alias database \
  -e POSTGRES_USER=pinchflat -e POSTGRES_PASSWORD="${DB_PASSWORD_OVERRIDE:-smoke}" -e POSTGRES_DB=pinchflat \
  postgres:16-alpine >/dev/null
for _ in $(seq 1 30); do
  docker exec "$ID-db" pg_isready -q -h 127.0.0.1 -U pinchflat && break
  sleep 1
done

docker run -d --name "$ID" --network "$ID" -e DATABASE_URL="$DB_URL" "$@" "$IMAGE" >/dev/null

if [ -n "${EXPECT_STOP:-}" ]; then
  code="$(timeout 120 docker wait "$ID")" || { echo "It kept running"; exit 1; }
  [ "$code" -ne 0 ]
  output="$(docker logs "$ID" 2>&1)"
  grep -qF "Pinchfork can't start." <<<"$output" && grep -qF "$EXPECT_STOP" <<<"$output"
  echo "ok: refuses to start and says \"$EXPECT_STOP\""
  exit 0
fi

wait_healthy
echo "ok: starts and answers"

page="$(docker exec "$ID" curl -fsSL http://localhost:8945/)"
grep -q "Welcome to Pinchfork" <<<"$page"
echo "ok: first-run page"

# yt-dlp exits with an error here (there's no link to download), but lists its plugins first
# Tried a few times because the app updates yt-dlp just after it starts.
for _ in $(seq 1 10); do
  plugins="$(docker exec "$ID" yt-dlp -v --plugin-dirs /etc/yt-dlp/plugins 2>&1 || true)"
  if grep -qi "bgutil" <<<"$plugins"; then break; fi
  sleep 3
done
grep -qi "bgutil" <<<"$plugins" || { echo "$plugins"; exit 1; }
echo "ok: PO token plugin loads"

for tool in ffmpeg ffprobe deno apprise pg_dump pg_restore; do
  docker exec "$ID" sh -c "command -v $tool" >/dev/null || { echo "missing: $tool"; exit 1; }
done
echo "ok: tools are there"

docker restart "$ID" >/dev/null
wait_healthy
echo "ok: starts again on the same database"
