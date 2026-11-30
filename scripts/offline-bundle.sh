#!/usr/bin/env bash
# Build a self-contained offline bundle (run on a machine WITH internet and Docker).
#
#   scripts/offline-bundle.sh WEST SOUTH EAST NORTH NAME [offline-prepare options...]
#   e.g. scripts/offline-bundle.sh 8.9 47.1 9.9 47.6 stgallen --satellite-zoom 14
#
# Options passed through: --street-zoom N (0 = none), --satellite-zoom N (0 = none),
# --elevation dem3,cop30 (models), --max-tiles N.
# Output: offline-bundles/NAME/ with images.tar.gz, pgdata.tar.gz, appdata.tar.gz,
# docker-compose.yml, load.sh, load.ps1, README.txt. Copy that folder to the offline PC.
#
# Env: SKIP_BUILD=1 to reuse an existing signalserver-gui:latest image;
#      COMPOSE_FILES="-f a.yml -f b.yml" to change the compose files used here;
#      AREA="label" names the map packs of this area (default NAME);
#      DOWNLOAD_ONLY=1 downloads without writing the bundle (to add several areas);
#      EXPORT_ONLY=1 writes the bundle from everything downloaded so far
#        (area arguments are ignored: EXPORT_ONLY=1 scripts/offline-bundle.sh 0 0 0 0 NAME).
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# -lt 5 ]]; then sed -n 2,18p "$0"; exit 2; fi
W=$1 S=$2 E=$3 N=$4 NAME=$5; shift 5
PROJECT=ssgbundle
COMPOSE="docker compose -p $PROJECT ${COMPOSE_FILES:--f docker-compose.yml}"
OUT="$PWD/offline-bundles/$NAME"
APP_IMAGE=signalserver-gui:latest
DB_IMAGE=postgis/postgis:16-3.4
step() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }

if [[ "${SKIP_BUILD:-0}" != "1" ]]; then
  step "Building the application image"
  $COMPOSE build
fi
docker image inspect "$DB_IMAGE" >/dev/null 2>&1 || docker pull "$DB_IMAGE"

step "Preparing the database (separate '$PROJECT' volumes; your normal data is untouched)"
$COMPOSE run --rm migrate

if [[ "${EXPORT_ONLY:-0}" != "1" ]]; then
  step "Downloading maps, imagery and elevation for ${AREA:-$NAME} [$W, $S, $E, $N]"
  $COMPOSE run --rm --no-deps api signalserver-gui offline-prepare "$W" "$S" "$E" "$N" --name "${AREA:-$NAME}" "$@"
fi

step "Stopping the database for a consistent copy"
$COMPOSE stop
if [[ "${DOWNLOAD_ONLY:-0}" == "1" ]]; then
  echo "Downloaded. Add more areas the same way, then: EXPORT_ONLY=1 $0 0 0 0 0 $NAME"
  exit 0
fi

mkdir -p "$OUT"
step "Saving Docker images"
docker save -o "$OUT/images.tar" "$APP_IMAGE" "$DB_IMAGE"
docker run --rm --user 0 --entrypoint gzip -v "$OUT":/b "$APP_IMAGE" -f /b/images.tar

for vol in pgdata appdata; do
  step "Archiving $vol"
  docker run --rm --user 0 --entrypoint tar -v "${PROJECT}_${vol}":/v:ro -v "$OUT":/b "$APP_IMAGE" \
    czf "/b/${vol}.tar.gz" -C /v .
done

cp offline/docker-compose.yml offline/load.sh offline/load.ps1 offline/README.txt "$OUT/"
chmod +x "$OUT/load.sh"
{
  echo "Signal Server GUI offline bundle: $NAME"
  echo "Area (W S E N): $W $S $E $N"
  echo "Options: $*"
  echo "Created: $(date -u +%Y-%m-%dT%H:%MZ)"
  echo "Commit: $(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
  du -h "$OUT"/*.tar.gz
} > "$OUT/manifest.txt"
$COMPOSE down >/dev/null 2>&1 || true

step "Done"
du -sh "$OUT"
echo "Copy '$OUT' to the offline PC and run load.ps1 (Windows) or ./load.sh."
echo "(The '$PROJECT' volumes are kept so a re-run only downloads what is missing;"
echo " remove them with: docker volume rm ${PROJECT}_pgdata ${PROJECT}_appdata)"
