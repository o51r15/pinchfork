#!/usr/bin/env bash
# Follows the README: puts the sample compose file in an empty folder, starts it unedited and
# opens the address. Only the image is swapped for the one to test.
#
#   tooling/compose_test.sh pinchfork:test
#
# Uses its own names and port, so it doesn't get in the way of a Pinchfork that's running.
set -euo pipefail

IMAGE="${1:?usage: tooling/compose_test.sh IMAGE}"
SAMPLE="$(cd "$(dirname "$0")/.." && pwd)/docker-compose.sample.yml"
FOLDER="$(mktemp -d)"
export PORT="${PORT:-8977}" COMPOSE_PROJECT_NAME="pf-compose-$$"

cleanup() {
  status=$?
  cd "$FOLDER"
  if [ "$status" -ne 0 ]; then
    echo "--- FAILED. Last lines from the app:"
    docker compose logs --tail 60 pinchfork 2>&1 || true
  fi
  docker compose down -v >/dev/null 2>&1 || true
  # The files belong to whoever PUID says, so let a container clear them
  docker run --rm -v "$FOLDER:/folder" postgres:16-alpine sh -c 'rm -rf /folder/*' || true
  rmdir "$FOLDER" 2>/dev/null || true
  exit "$status"
}
trap cleanup EXIT

sed -e "s#image: ghcr.io/o51r15/pinchfork:latest#image: $IMAGE#" -e '/container_name:/d' "$SAMPLE" >"$FOLDER/docker-compose.yml"
cd "$FOLDER"
docker compose up -d --quiet-pull

for _ in $(seq 1 60); do
  if curl -fsS -o /dev/null "http://localhost:$PORT/healthcheck" 2>/dev/null; then break; fi
  sleep 2
done
page="$(curl -fsSL "http://localhost:$PORT/")"
grep -q "Welcome to Pinchfork" <<<"$page"
echo "ok: the sample compose file works unedited"

[ "$(stat -c %u config downloads backups | sort -u)" = "1000" ]
docker compose exec -T -u 1000 pinchfork sh -c 'touch /downloads/a /config/a /backups/a'
echo "ok: the folders belong to the first user, not to root"

docker compose exec -T pinchfork curl -fsS -o /dev/null http://bgutil-provider:4416/ping
echo "ok: the token server answers"
