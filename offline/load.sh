#!/usr/bin/env bash
# Load and start an offline Signal Server GUI bundle. Needs only Docker.
#   ./load.sh            first run: load images, restore data, start
#   ./load.sh --force    replace existing Signal Server data with the bundle's
set -euo pipefail
cd "$(dirname "$0")"
FORCE=0; [[ "${1:-}" == "--force" ]] && FORCE=1

echo "==> Loading Docker images (a few minutes)"
docker load -i images.tar.gz

restore() {  # volume archive
  local vol="$1" archive="$2"
  docker volume create "$vol" >/dev/null
  local used
  used=$(docker run --rm --user 0 --entrypoint sh -v "$vol":/v signalserver-gui:latest -c 'ls -A /v | wc -l')
  if [[ "$used" != "0" && $FORCE == 0 ]]; then
    echo "    $vol already has data: kept (use --force to replace it with the bundle)"
    return
  fi
  echo "==> Restoring $vol"
  docker run --rm --user 0 --entrypoint sh -v "$vol":/v -v "$PWD":/b signalserver-gui:latest \
    -c "find /v -mindepth 1 -delete && tar xzf /b/$archive -C /v"
}
docker compose -f docker-compose.yml down >/dev/null 2>&1 || true
restore signalserver_pgdata pgdata.tar.gz
restore signalserver_appdata appdata.tar.gz

echo "==> Starting"
docker compose -f docker-compose.yml up -d
echo "Open http://localhost:${PORT:-8080}  (stop: docker compose -f docker-compose.yml down)"
