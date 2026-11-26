#!/usr/bin/env bash
# Starts a throwaway Jellyfin (or Emby) server in Docker with the generated test library,
# completes the startup wizard through the API and adds the Movies / TV Shows / Music libraries.
#
# Usage:
#   Scripts/ci/jellyfin-test-server.sh up   [jellyfin|emby]
#   Scripts/ci/jellyfin-test-server.sh down [jellyfin|emby]
#
# After `up`, run the live suite with the printed environment, e.g.:
#   PILOTHOUSE_JELLYFIN_URL=http://127.0.0.1:48096 PILOTHOUSE_JELLYFIN_USER=pilothouse-test \
#   PILOTHOUSE_JELLYFIN_PASSWORD=pilothouse-test-only swift test --filter Jellyfin
#
# TEST-ONLY CREDENTIALS: the user/password below exist only inside the disposable container.
set -euo pipefail

CMD="${1:-up}"
FLAVOR="${2:-jellyfin}"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="${PILOTHOUSE_CI_DIR:-${TMPDIR:-/tmp}/pilothouse-ci}"
MEDIA="$WORK/media"
TEST_USER="pilothouse-test"            # test-only
TEST_PASSWORD="pilothouse-test-only"   # test-only

case "$FLAVOR" in
  jellyfin) IMAGE="jellyfin/jellyfin:latest"; PORT="${PILOTHOUSE_JELLYFIN_PORT:-48096}"; NAME="pilothouse-ci-jellyfin"; CFG="/config"; PREFIX="" ;;
  emby)     IMAGE="emby/embyserver:latest";   PORT="${PILOTHOUSE_EMBY_PORT:-48097}";     NAME="pilothouse-ci-emby";     CFG="/config"; PREFIX="/emby" ;;
  *) echo "unknown flavor $FLAVOR" >&2; exit 2 ;;
esac
BASE="http://127.0.0.1:$PORT"
UPPER=$(printf %s "$FLAVOR" | tr a-z A-Z)
AUTH_CLIENT='MediaBrowser Client="PilothouseCI", Device="CI", DeviceId="pilothouse-ci", Version="1.0"'

down() {
  docker rm -f "$NAME" >/dev/null 2>&1 || true
  rm -rf "$WORK/$FLAVOR-config"
  echo "$NAME removed"
}

wait_http() { # url, tries
  for _ in $(seq 1 "${2:-120}"); do
    if curl -fsS -o /dev/null "$1" 2>/dev/null; then return 0; fi
    sleep 1
  done
  echo "timed out waiting for $1" >&2; return 1
}

api() { # method path [json]
  local m="$1" p="$2" body="${3:-}"
  local hdr="$AUTH_CLIENT"
  [ -n "${TOKEN:-}" ] && hdr="$AUTH_CLIENT, Token=\"$TOKEN\""
  if [ -n "$body" ]; then
    curl -fsS -X "$m" "$BASE$PREFIX$p" -H "Authorization: $hdr" -H "X-Emby-Authorization: $hdr" \
      ${TOKEN:+-H "X-Emby-Token: $TOKEN"} -H 'Content-Type: application/json' -d "$body"
  else
    curl -fsS -X "$m" "$BASE$PREFIX$p" -H "Authorization: $hdr" -H "X-Emby-Authorization: $hdr" \
      ${TOKEN:+-H "X-Emby-Token: $TOKEN"} -H 'Content-Length: 0'
  fi
}

up() {
  command -v docker >/dev/null || { echo "docker is required" >&2; exit 1; }
  mkdir -p "$WORK"
  if [ ! -f "$MEDIA/.complete" ]; then
    rm -rf "$MEDIA"
    "$ROOT/Scripts/test-media/generate.sh" "$MEDIA" 20 >/dev/null
    touch "$MEDIA/.complete"
  fi
  down >/dev/null
  mkdir -p "$WORK/$FLAVOR-config"
  docker run -d --name "$NAME" -p "127.0.0.1:$PORT:8096" \
    -v "$WORK/$FLAVOR-config:$CFG" -v "$MEDIA:/media:ro" "$IMAGE" >/dev/null
  echo "waiting for $FLAVOR on $BASE…"
  wait_http "$BASE$PREFIX/System/Info/Public" 180

  if [ "$FLAVOR" = jellyfin ]; then
    # Jellyfin answers before the wizard endpoints are ready.
    for _ in $(seq 1 60); do api GET /Startup/Configuration >/dev/null 2>&1 && break; sleep 1; done
    api POST /Startup/Configuration '{"UICulture":"en-US","MetadataCountryCode":"US","PreferredMetadataLanguage":"en"}' >/dev/null
    api GET /Startup/User >/dev/null
    api POST /Startup/User "{\"Name\":\"$TEST_USER\",\"Password\":\"$TEST_PASSWORD\"}" >/dev/null
    api POST /Startup/RemoteAccess '{"EnableRemoteAccess":true,"EnableAutomaticPortMapping":false}' >/dev/null
    api POST /Startup/Complete >/dev/null
  else
    # Emby: older servers expose the same /Startup API under /emby. Emby 4.10 answers 401 to every /Startup call
    # (even from inside the container), so its wizard cannot be scripted there: the container is left running for
    # a manual setup and the Emby live suite stays skipped (unit tests cover the Emby mapping).
    for _ in $(seq 1 60); do curl -fsS -o /dev/null "$BASE$PREFIX/Users/Public" 2>/dev/null && break; sleep 1; done
    if ! api GET /Startup/Configuration >/dev/null 2>&1; then
      echo "Emby's startup wizard is not scriptable on this version. Finish it at $BASE/web with user" >&2
      echo "'$TEST_USER' / '$TEST_PASSWORD' (test-only) and add the libraries, or run '$0 down emby'." >&2
      exit 3
    fi
    api POST /Startup/Configuration '{"UICulture":"en-US","MetadataCountryCode":"US","PreferredMetadataLanguage":"en"}' >/dev/null
    api GET /Startup/User >/dev/null
    api POST /Startup/User "{\"Name\":\"$TEST_USER\",\"Password\":\"$TEST_PASSWORD\"}" >/dev/null
    api POST /Startup/Complete >/dev/null
  fi

  # Sign in.
  local resp
  resp=$(api POST /Users/AuthenticateByName "{\"Username\":\"$TEST_USER\",\"Pw\":\"$TEST_PASSWORD\"}")
  TOKEN=$(printf '%s' "$resp" | python3 -c 'import json,sys; print(json.load(sys.stdin)["AccessToken"])')

  # Quick Connect (Jellyfin): make sure it is available.
  if [ "$FLAVOR" = jellyfin ]; then
    api GET /System/Configuration | python3 -c 'import json,sys; c=json.load(sys.stdin); c["QuickConnectAvailable"]=True; print(json.dumps(c))' > "$WORK/sysconf.json"
    api POST /System/Configuration "$(cat "$WORK/sysconf.json")" >/dev/null || true
    rm -f "$WORK/sysconf.json"
  fi

  # Libraries.
  local opts='{"LibraryOptions":{"EnableRealtimeMonitor":true,"EnableChapterImageExtraction":false,"EnableTrickplayImageExtraction":true,"ExtractTrickplayImagesDuringLibraryScan":true}}'
  api POST "/Library/VirtualFolders?name=Movies&collectionType=movies&paths=%2Fmedia%2FMovies&refreshLibrary=false" "$opts" >/dev/null
  api POST "/Library/VirtualFolders?name=TV%20Shows&collectionType=tvshows&paths=%2Fmedia%2FTV%20Shows&refreshLibrary=false" "$opts" >/dev/null
  api POST "/Library/VirtualFolders?name=Music&collectionType=music&paths=%2Fmedia%2FMusic&refreshLibrary=false" "$opts" >/dev/null
  api POST /Library/Refresh >/dev/null

  # Wait for the scan: 5 movies (4 titles), 6 episodes, 3 tracks.
  echo "waiting for the library scan…"
  local uid
  uid=$(printf '%s' "$resp" | python3 -c 'import json,sys; print(json.load(sys.stdin)["User"]["Id"])')
  for _ in $(seq 1 180); do
    local counts
    counts=$(api GET "/Items/Counts?UserId=$uid" 2>/dev/null || echo '{}')
    if printf '%s' "$counts" | python3 -c 'import json,sys; c=json.load(sys.stdin); sys.exit(0 if c.get("MovieCount",0)>=4 and c.get("EpisodeCount",0)>=6 and c.get("SongCount",0)>=3 else 1)' 2>/dev/null; then
      # Let the scan task settle (media probing finishes after items appear).
      for _ in $(seq 1 120); do
        running=$(api GET /ScheduledTasks 2>/dev/null | python3 -c 'import json,sys; print(sum(1 for t in json.load(sys.stdin) if t.get("State")=="Running" and t.get("Key") in ("RefreshLibrary",)))' 2>/dev/null || echo 0)
        [ "$running" = 0 ] && break
        sleep 1
      done
      echo "scan complete: $counts"
      echo
      echo "export PILOTHOUSE_${UPPER}_URL=$BASE"
      echo "export PILOTHOUSE_${UPPER}_USER=$TEST_USER"
      echo "export PILOTHOUSE_${UPPER}_PASSWORD=$TEST_PASSWORD"
      return 0
    fi
    sleep 2
  done
  echo "library scan did not finish" >&2
  exit 1
}

case "$CMD" in
  up) up ;;
  down) down ;;
  *) echo "usage: $0 up|down [jellyfin|emby]" >&2; exit 2 ;;
esac
