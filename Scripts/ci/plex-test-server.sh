#!/usr/bin/env bash
# Throwaway, unclaimed Plex Media Server for the Plex provider's live tests.
#
# Usage:
#   Scripts/ci/plex-test-server.sh up     # generate the test library (once), start PMS, create libraries, wait for scans
#   Scripts/ci/plex-test-server.sh down   # remove the container and its anonymous volumes
#
# Then: PILOTHOUSE_PLEX_URL=http://127.0.0.1:42400 swift test --filter Plex
#
# How it works (verified with plexinc/pms-docker:latest):
# - The server is never claimed (no PLEX_CLAIM). An unclaimed PMS answers every API call without a token
#   to clients inside `allowedNetworks`, which ALLOWED_NETWORKS sets to the private ranges (docker bridge,
#   OrbStack/Docker Desktop port forwarding and the host all fall inside them).
# - Libraries are created through the API on the unclaimed server:
#     POST /library/sections?name=&type=movie|show|artist&agent=&scanner=&language=&location=
#   Creating a section starts its scan; the script then polls each section's totalSize.
# - Metadata agents need plex.tv, so titles stay as parsed from file names (that is all the tests need).
#
# Environment:
#   PILOTHOUSE_PLEX_PORT       host port (default 42400)
#   PILOTHOUSE_PLEX_MEDIA_DIR  test library (default <repo>/.build/plex-test-media, generated if missing)
#   PILOTHOUSE_PLEX_TIMEOUT    seconds to wait for startup and scans (default 300)
#   PILOTHOUSE_PLEX_IMAGE      image (default plexinc/pms-docker:latest)

set -euo pipefail

NAME="pilothouse-ci-plex"
PORT="${PILOTHOUSE_PLEX_PORT:-42400}"
IMAGE="${PILOTHOUSE_PLEX_IMAGE:-plexinc/pms-docker:latest}"
TIMEOUT="${PILOTHOUSE_PLEX_TIMEOUT:-300}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
MEDIA="${PILOTHOUSE_PLEX_MEDIA_DIR:-$REPO_ROOT/.build/plex-test-media}"
BASE="http://127.0.0.1:$PORT"

log() { printf '[plex] %s\n' "$*" >&2; }
die() { log "error: $*"; exit 1; }

api() { # api METHOD PATH [curl args…]
  local method="$1" path="$2"; shift 2
  curl -fsS -X "$method" -H 'Accept: application/json' \
    -H 'X-Plex-Client-Identifier: pilothouse-ci' -H 'X-Plex-Product: Pilothouse CI' "$@" "$BASE$path"
}

wait_until() { # wait_until DESCRIPTION COMMAND…
  local what="$1"; shift
  local deadline=$((SECONDS + TIMEOUT))
  until "$@" >/dev/null 2>&1; do
    [ $SECONDS -lt $deadline ] || die "timed out waiting for $what"
    sleep 2
  done
}

section_id() { # section_id TITLE
  api GET /library/sections | python3 -c '
import json, sys
title = sys.argv[1]
for d in json.load(sys.stdin)["MediaContainer"].get("Directory", []):
    if d["title"] == title: print(d["key"])' "$1"
}

total() { # total SECTION TYPE
  api GET "/library/sections/$1/all?type=$2&X-Plex-Container-Start=0&X-Plex-Container-Size=0" \
    | python3 -c 'import json,sys; print(json.load(sys.stdin)["MediaContainer"].get("totalSize", 0))'
}

has_at_least() { [ "$(total "$1" "$2")" -ge "$3" ]; }

add_section() { # add_section TITLE TYPE AGENT SCANNER LOCATION
  if [ -n "$(section_id "$1")" ]; then return; fi
  log "creating library '$1'"
  # Right after boot PMS answers 400 "the server is still starting up" for a while: retry.
  wait_until "library '$1' to be created" api POST /library/sections -G \
    --data-urlencode "name=$1" --data-urlencode "type=$2" --data-urlencode "agent=$3" \
    --data-urlencode "scanner=$4" --data-urlencode "language=en-US" --data-urlencode "location=$5"
}

cmd_up() {
  command -v docker >/dev/null || die "docker is required"
  if [ ! -f "$MEDIA/.complete" ]; then
    log "generating test media in $MEDIA"
    rm -rf "$MEDIA"
    "$REPO_ROOT/Scripts/test-media/generate.sh" "$MEDIA" 20 >/dev/null
    touch "$MEDIA/.complete"
  fi
  # A sidecar subtitle (generate.sh only embeds them) to exercise /library/streams/{id}.
  local sidecar="$MEDIA/Movies/Direct Play Sample (2001)/Direct Play Sample (2001).en.srt"
  [ -f "$sidecar" ] || printf '1\n00:00:01,000 --> 00:00:04,000\nSidecar subtitle line.\n\n2\n00:00:05,000 --> 00:00:08,000\nSecond sidecar line.\n' > "$sidecar"
  if ! docker ps --format '{{.Names}}' | grep -qx "$NAME"; then
    docker rm -fv "$NAME" >/dev/null 2>&1 || true
    log "starting $IMAGE on port $PORT"
    docker run -d --name "$NAME" \
      -p "127.0.0.1:$PORT:32400" \
      -e TZ=UTC \
      -e ALLOWED_NETWORKS="10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,127.0.0.0/8" \
      -v "$MEDIA:/data:ro" \
      "$IMAGE" >/dev/null
  fi
  wait_until "PMS to answer /identity" api GET /identity
  wait_until "the library API" api GET /library/sections

  add_section "Movies" movie tv.plex.agents.movie "Plex Movie" /data/Movies
  add_section "TV Shows" show tv.plex.agents.series "Plex TV Series" "/data/TV Shows"
  add_section "Music" artist tv.plex.agents.music "Plex Music" /data/Music

  local movies shows music
  movies="$(section_id Movies)"; shows="$(section_id "TV Shows")"; music="$(section_id Music)"
  # 4 movies, 1 show with 6 episodes (type 4), 1 artist.
  wait_until "the Movies scan" has_at_least "$movies" 1 4
  wait_until "the TV Shows scan" has_at_least "$shows" 4 6
  wait_until "the Music scan" has_at_least "$music" 8 1
  # Media analysis (streams) runs right after the scan; wait until the 4K sample has its streams.
  wait_until "media analysis" sh -c "curl -fsS -H 'Accept: application/json' '$BASE/library/sections/$movies/all?includeGuids=1' | grep -q '\"videoCodec\":\"hevc\"'"
  # Video preview thumbnails (BIF) are off until generated: ask for them now, for the MP4 sample at least.
  api PUT "/:/prefs?GenerateBIFBehavior=asap" >/dev/null
  api PUT "/library/sections/$movies/analyze" >/dev/null
  wait_until "preview thumbnails" sh -c "curl -fsS -o /dev/null '$BASE/library/parts/1/indexes/sd'"
  log "ready: movies=$movies shows=$shows music=$music"
  echo "PILOTHOUSE_PLEX_URL=$BASE"
}

cmd_down() {
  docker rm -fv "$NAME" >/dev/null 2>&1 || true
  log "removed $NAME"
}

case "${1:-}" in
  up) cmd_up ;;
  down) cmd_down ;;
  *) echo "usage: $0 up|down" >&2; exit 2 ;;
esac
