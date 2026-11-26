#!/usr/bin/env bash
# Starts throwaway service containers (linuxserver.io images), waits until each one answers,
# extracts or sets its credentials, and exports them for ContainerIntegrationTests.
#
# Usage:
#   Scripts/ci/bootstrap-services.sh start   # start containers (if needed) + bootstrap
#   Scripts/ci/bootstrap-services.sh env     # bootstrap containers that are already running
#   Scripts/ci/bootstrap-services.sh logs    # print the last log lines of every container
#   Scripts/ci/bootstrap-services.sh stop    # remove containers and their anonymous volumes
#
# Environment:
#   PILOTHOUSE_CI_SERVICES   space-separated subset (default: every service below)
#   PILOTHOUSE_CI_IMAGE_TAG  image tag for every service (default: latest)
#   PILOTHOUSE_CI_ENV_FILE   where to write the exported variables (default: <repo>/.build/ci-services.env, git-ignored)
#   PILOTHOUSE_CI_<SERVICE>_PORT  override a host port (e.g. PILOTHOUSE_CI_RADARR_PORT=27878)
#   PILOTHOUSE_CI_TIMEOUT    seconds to wait for each service (default: 240)
#
# Variables exported (also appended to $GITHUB_ENV when running in GitHub Actions):
#   PILOTHOUSE_CI_CONTAINERS=1
#   PILOTHOUSE_CI_<SERVICE>_URL, _API_KEY, _USERNAME, _PASSWORD
#
# Credentials are generated per run and never leave the machine; nothing here is a secret.

set -euo pipefail

ALL_SERVICES="radarr sonarr prowlarr qbittorrent lidarr bazarr transmission deluge rtorrent sabnzbd nzbget"
SERVICES="${PILOTHOUSE_CI_SERVICES:-$ALL_SERVICES}"
TAG="${PILOTHOUSE_CI_IMAGE_TAG:-latest}"
TIMEOUT="${PILOTHOUSE_CI_TIMEOUT:-240}"
PREFIX="pilothouse-ci"
HOST="127.0.0.1"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
ENV_FILE="${PILOTHOUSE_CI_ENV_FILE:-$REPO_ROOT/.build/ci-services.env}"

log() { printf '[bootstrap] %s\n' "$*" >&2; }
die() { log "error: $*"; exit 1; }

upper() { printf '%s' "$1" | tr '[:lower:]' '[:upper:]'; }

# Random credential, alphanumeric (safe in URLs, YAML, INI and shell).
random_secret() { LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c "${1:-24}" || true; }

# Container port of each service.
container_port() {
  case "$1" in
    radarr) echo 7878 ;; sonarr) echo 8989 ;; prowlarr) echo 9696 ;; lidarr) echo 8686 ;;
    # qBittorrent rejects requests whose Host header port differs from its own WebUI port
    # ("Invalid Host header, port mismatch"), so it listens on the host port inside the container too.
    qbittorrent) host_port qbittorrent ;;
    bazarr) echo 6767 ;; transmission) echo 9091 ;;
    deluge) echo 8112 ;; sabnzbd) echo 8080 ;; nzbget) echo 6789 ;;
    # crazymax/rtorrent-rutorrent serves rTorrent's XML-RPC (SCGI over HTTP) at /RPC2 on 8000.
    rtorrent) echo 8000 ;;
    *) die "unknown service '$1'" ;;
  esac
}

# Unusual default host ports, so a real stack on the same machine is never touched.
host_port() {
  local var default
  var="PILOTHOUSE_CI_$(upper "$1")_PORT"
  case "$1" in
    radarr) default=17878 ;; sonarr) default=18989 ;; prowlarr) default=19696 ;; lidarr) default=18686 ;;
    bazarr) default=16767 ;; qbittorrent) default=18080 ;; transmission) default=19091 ;;
    deluge) default=18112 ;; sabnzbd) default=18085 ;; nzbget) default=16789 ;; rtorrent) default=18000 ;;
    *) die "unknown service '$1'" ;;
  esac
  echo "${!var:-$default}"
}

container() { echo "$PREFIX-$1"; }

# Docker image of a service: linuxserver.io, except rTorrent (no linuxserver image exposes XML-RPC).
image_of() {
  case "$1" in
    rtorrent) echo "crazymax/rtorrent-rutorrent:${PILOTHOUSE_CI_RTORRENT_TAG:-latest}" ;;
    *) echo "lscr.io/linuxserver/$1:$TAG" ;;
  esac
}
base_url() { echo "http://$HOST:$(host_port "$1")"; }

# ---------------------------------------------------------------------------
# Exported variables
#
# Services bootstrap in parallel subshells, so each one appends to its own file in WORK_DIR
# (EXPORT_FILE); cmd_bootstrap merges them in a stable order.

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT
EXPORT_FILE="$WORK_DIR/_common.env"

export_var() {
  local name="$1" value="$2" secret="${3:-}"
  if [[ -n "$secret" && -n "${GITHUB_ACTIONS:-}" ]]; then
    echo "::add-mask::$value"
  fi
  printf '%s=%s\n' "$name" "$value" >>"$EXPORT_FILE"
}

write_exports() {
  local svc
  (
    umask 077
    for svc in $SERVICES; do cat "$WORK_DIR/$svc.env" 2>/dev/null || true; done
    cat "$WORK_DIR/_common.env"
  ) >"$WORK_DIR/all.env"
  mkdir -p "$(dirname "$ENV_FILE")"
  install -m 600 "$WORK_DIR/all.env" "$ENV_FILE"
  if [[ -n "${GITHUB_ENV:-}" ]]; then cat "$WORK_DIR/all.env" >>"$GITHUB_ENV"; fi
  log "wrote $(wc -l <"$WORK_DIR/all.env" | tr -d ' ') variables to $ENV_FILE"
}

# ---------------------------------------------------------------------------
# Waiting helpers

# wait_until <description> <command…>: retries the command every 2 s until it succeeds or TIMEOUT.
wait_until() {
  local what="$1"; shift
  local deadline=$((SECONDS + TIMEOUT))
  until "$@" >/dev/null 2>&1; do
    if ((SECONDS >= deadline)); then
      log "timed out after ${TIMEOUT}s waiting for $what"
      return 1
    fi
    sleep 2
  done
  log "ready: $what"
}

# http_status <url> [curl args…]: prints the HTTP status code (000 when unreachable).
http_status() {
  local url="$1"; shift
  curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$@" "$url" || true
}

# http_is <expected-regex> <url> [curl args…]
http_is() {
  local expected="$1" url="$2"; shift 2
  [[ "$(http_status "$url" "$@")" =~ ^($expected)$ ]]
}

file_has() { docker exec "$1" sh -c "grep -qE '$3' '$2'" 2>/dev/null; }

# ---------------------------------------------------------------------------
# Containers

start_one() {
  local svc="$1" name image
  name="$(container "$svc")"
  image="$(image_of "$svc")"
  if docker ps -a --format '{{.Names}}' | grep -qx "$name"; then
    log "$name already exists; starting it if stopped"
    docker start "$name" >/dev/null
    return
  fi

  local -a extra=()
  case "$svc" in
    transmission)
      TRANSMISSION_USER="ci"; TRANSMISSION_PASS="$(random_secret)"
      extra+=(-e "USER=$TRANSMISSION_USER" -e "PASS=$TRANSMISSION_PASS")
      ;;
    nzbget)
      NZBGET_USER="ci"; NZBGET_PASS="$(random_secret)"
      extra+=(-e "NZBGET_USER=$NZBGET_USER" -e "NZBGET_PASS=$NZBGET_PASS")
      ;;
    qbittorrent)
      extra+=(-e "WEBUI_PORT=$(container_port qbittorrent)")
      ;;
  esac

  log "starting $name ($image) on $HOST:$(host_port "$svc")"
  docker run -d --name "$name" \
    --label io.github.pilothouse.ci=1 \
    -e PUID=1000 -e PGID=1000 -e TZ=Etc/UTC \
    ${extra[@]+"${extra[@]}"} \
    -p "$HOST:$(host_port "$svc"):$(container_port "$svc")" \
    "$image" >/dev/null
}

# Persist generated basic-auth credentials inside the container so `env` can be re-run later.
remember() { docker exec "$(container "$1")" sh -c "printf '%s\n' '$2' > /config/.pilothouse-ci-cred"; }
recall() { docker exec "$(container "$1")" cat /config/.pilothouse-ci-cred 2>/dev/null || true; }

# ---------------------------------------------------------------------------
# Per-service bootstrap

servarr_api_version() { case "$1" in radarr|sonarr) echo v3 ;; *) echo v1 ;; esac; }

bootstrap_servarr() {
  local svc="$1" name key url
  name="$(container "$svc")"
  url="$(base_url "$svc")"
  wait_until "$svc config.xml" file_has "$name" /config/config.xml '<ApiKey>[^<]+</ApiKey>'
  key="$(docker exec "$name" sed -n 's:.*<ApiKey>\([^<]*\)</ApiKey>.*:\1:p' /config/config.xml | head -n1)"
  [[ -n "$key" ]] || die "$svc: no ApiKey in config.xml"
  wait_until "$svc API" http_is 200 "$url/api/$(servarr_api_version "$svc")/system/status" -H "X-Api-Key: $key"
  local up; up="$(upper "$svc")"
  export_var "PILOTHOUSE_CI_${up}_URL" "$url"
  export_var "PILOTHOUSE_CI_${up}_API_KEY" "$key" secret
}

# qBittorrent (linuxserver) generates a temporary WebUI password and prints it in the logs.
# Log in with it once and set a known random password through the WebUI API.
# Success is "Ok." (HTTP 200) up to qBittorrent 5.0 and an empty HTTP 204 from 5.1 on.
qbit_login() {
  local url="$1" user="$2" pass="$3" jar="$4"
  local out
  out="$(curl -s --max-time 5 -c "$jar" -H "Referer: $url" -w '|%{http_code}' \
    --data-urlencode "username=$user" --data-urlencode "password=$pass" "$url/api/v2/auth/login" || true)"
  [[ "$out" == "Ok.|200" || "$out" == "|204" ]] && grep -q SID "$jar"
}

bootstrap_qbittorrent() {
  local name url jar user="admin" pass="" temp=""
  name="$(container qbittorrent)"
  url="$(base_url qbittorrent)"
  jar="$(mktemp)"
  wait_until "qBittorrent WebUI" http_is '200|401|403' "$url/api/v2/app/version"

  pass="$(recall qbittorrent)"
  if [[ -n "$pass" ]] && qbit_login "$url" "$user" "$pass" "$jar"; then
    log "qBittorrent: reusing the password set by a previous run"
  else
    wait_until "qBittorrent temporary password" sh -c \
      "docker logs '$name' 2>&1 | grep -q 'temporary password'"
    temp="$(docker logs "$name" 2>&1 | sed -n 's/.*temporary password[^:]*: *\([^ ]*\).*/\1/p' | tail -n1 | tr -d '\r')"
    [[ -n "$temp" ]] || die "qBittorrent: temporary password not found in logs"
    qbit_login "$url" "$user" "$temp" "$jar" || die "qBittorrent: login with the temporary password failed"
    pass="$(random_secret)"
    local status
    status="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 -b "$jar" -H "Referer: $url" \
      --data-urlencode "json={\"web_ui_password\":\"$pass\"}" "$url/api/v2/app/setPreferences")"
    [[ "$status" == 200 ]] || die "qBittorrent: setPreferences returned HTTP $status"
    remember qbittorrent "$pass"
    qbit_login "$url" "$user" "$pass" "$jar" || die "qBittorrent: login with the new password failed"
    log "qBittorrent: WebUI password set"
  fi
  rm -f "$jar"
  export_var PILOTHOUSE_CI_QBITTORRENT_URL "$url"
  export_var PILOTHOUSE_CI_QBITTORRENT_USERNAME "$user"
  export_var PILOTHOUSE_CI_QBITTORRENT_PASSWORD "$pass" secret
}

bootstrap_bazarr() {
  local name url key
  name="$(container bazarr)"
  url="$(base_url bazarr)"
  # Bazarr ≥ 1.4 writes config/config.yaml; the key lives in the `auth:` section.
  wait_until "bazarr config.yaml" file_has "$name" /config/config/config.yaml '^auth:'
  key="$(docker exec "$name" awk '
    /^[^[:space:]]/ { in_auth = ($0 ~ /^auth:/) }
    in_auth && $1 == "apikey:" { gsub(/["'\'']/, "", $2); print $2; exit }
  ' /config/config/config.yaml)"
  [[ -n "$key" ]] || die "bazarr: no auth.apikey in config.yaml"
  wait_until "bazarr API" http_is 200 "$url/api/system/status" -H "X-API-KEY: $key"
  export_var PILOTHOUSE_CI_BAZARR_URL "$url"
  export_var PILOTHOUSE_CI_BAZARR_API_KEY "$key" secret
}

bootstrap_transmission() {
  local url cred user pass
  url="$(base_url transmission)"
  if [[ -n "${TRANSMISSION_PASS:-}" ]]; then
    user="$TRANSMISSION_USER"; pass="$TRANSMISSION_PASS"
    wait_until "transmission container" docker exec "$(container transmission)" true
    remember transmission "$user:$pass"
  else
    cred="$(recall transmission)"; user="${cred%%:*}"; pass="${cred#*:}"
  fi
  [[ -n "$pass" ]] || die "transmission: credentials unknown; recreate the container (stop, then start)"
  # 409 = authenticated, missing X-Transmission-Session-Id (the expected first answer).
  wait_until "transmission RPC" http_is 409 "$url/transmission/rpc" -u "$user:$pass"
  export_var PILOTHOUSE_CI_TRANSMISSION_URL "$url"
  export_var PILOTHOUSE_CI_TRANSMISSION_USERNAME "$user"
  export_var PILOTHOUSE_CI_TRANSMISSION_PASSWORD "$pass" secret
}

deluge_login() {
  local out
  out="$(curl -s --max-time 5 -H 'Content-Type: application/json' \
    -d "{\"method\":\"auth.login\",\"params\":[\"$2\"],\"id\":1}" "$1/json" || true)"
  [[ "$out" == *'"result": true'* || "$out" == *'"result":true'* ]]
}

bootstrap_deluge() {
  local url pass="deluge"
  url="$(base_url deluge)"
  # The linuxserver image ships the Deluge web UI default password; good enough for a throwaway container.
  wait_until "deluge web UI" deluge_login "$url" "$pass"
  export_var PILOTHOUSE_CI_DELUGE_URL "$url"
  export_var PILOTHOUSE_CI_DELUGE_PASSWORD "$pass" secret
}

bootstrap_sabnzbd() {
  local name url key
  name="$(container sabnzbd)"
  url="$(base_url sabnzbd)"
  wait_until "sabnzbd.ini" file_has "$name" /config/sabnzbd.ini '^api_key = [0-9a-f]+'
  key="$(docker exec "$name" sed -n 's/^api_key = \([0-9a-f]*\).*/\1/p' /config/sabnzbd.ini | head -n1)"
  [[ -n "$key" ]] || die "sabnzbd: no api_key in sabnzbd.ini"
  wait_until "sabnzbd API" http_is 200 "$url/api?mode=queue&output=json&apikey=$key"
  export_var PILOTHOUSE_CI_SABNZBD_URL "$url"
  export_var PILOTHOUSE_CI_SABNZBD_API_KEY "$key" secret
}

bootstrap_nzbget() {
  local url cred user pass
  url="$(base_url nzbget)"
  if [[ -n "${NZBGET_PASS:-}" ]]; then
    user="$NZBGET_USER"; pass="$NZBGET_PASS"
    wait_until "nzbget container" docker exec "$(container nzbget)" true
    remember nzbget "$user:$pass"
  else
    cred="$(recall nzbget)"; user="${cred%%:*}"; pass="${cred#*:}"
  fi
  [[ -n "$pass" ]] || die "nzbget: credentials unknown; recreate the container (stop, then start)"
  wait_until "nzbget JSON-RPC" http_is 200 "$url/jsonrpc/version" -u "$user:$pass"
  # The stock config's Server1 is a placeholder (my.newsserver.com); turn it off so test jobs never
  # try to reach the internet, then reload the config.
  if file_has "$(container nzbget)" /config/nzbget.conf '^Server1.Active=yes'; then
    docker exec "$(container nzbget)" sed -i 's/^Server1.Active=yes/Server1.Active=no/' /config/nzbget.conf
    curl -s -o /dev/null --max-time 5 -u "$user:$pass" -d '{"method":"reload","params":[]}' "$url/jsonrpc" || true
    sleep 2
    wait_until "nzbget JSON-RPC after reload" http_is 200 "$url/jsonrpc/version" -u "$user:$pass"
  fi
  export_var PILOTHOUSE_CI_NZBGET_URL "$url"
  export_var PILOTHOUSE_CI_NZBGET_USERNAME "$user"
  export_var PILOTHOUSE_CI_NZBGET_PASSWORD "$pass" secret
}

# rTorrent XML-RPC without authentication (the container is bound to 127.0.0.1 only).
rtorrent_ready() {
  curl -s --max-time 5 -H 'Content-Type: text/xml' \
    -d '<?xml version="1.0"?><methodCall><methodName>system.client_version</methodName><params/></methodCall>' \
    "$1/RPC2" | grep -q '<string>'
}

bootstrap_rtorrent() {
  local url
  url="$(base_url rtorrent)"
  wait_until "rtorrent XML-RPC" rtorrent_ready "$url"
  export_var PILOTHOUSE_CI_RTORRENT_URL "$url"
}

bootstrap_one() {
  case "$1" in
    radarr|sonarr|prowlarr|lidarr) bootstrap_servarr "$1" ;;
    qbittorrent) bootstrap_qbittorrent ;;
    bazarr) bootstrap_bazarr ;;
    transmission) bootstrap_transmission ;;
    deluge) bootstrap_deluge ;;
    rtorrent) bootstrap_rtorrent ;;
    sabnzbd) bootstrap_sabnzbd ;;
    nzbget) bootstrap_nzbget ;;
    *) die "unknown service '$1'" ;;
  esac
}

# ---------------------------------------------------------------------------
# Commands

cmd_bootstrap() {
  local svc i=0 failed=() pids=()
  # One subshell per service, run in parallel. Each is a plain command (not an `if` condition)
  # so `set -e` stays active inside it and any failing step aborts that service only.
  for svc in $SERVICES; do
    (EXPORT_FILE="$WORK_DIR/$svc.env"; bootstrap_one "$svc") &
    pids+=($!)
  done
  for svc in $SERVICES; do
    wait "${pids[$i]}" || failed+=("$svc")
    i=$((i + 1))
  done
  export_var PILOTHOUSE_CI_CONTAINERS 1
  write_exports
  if ((${#failed[@]})); then
    log "failed: ${failed[*]}"
    cmd_logs "${failed[@]}"
    exit 1
  fi
}

cmd_start() {
  command -v docker >/dev/null || die "docker is required"
  command -v curl >/dev/null || die "curl is required"
  local svc
  for svc in $SERVICES; do start_one "$svc"; done
  cmd_bootstrap
}

cmd_logs() {
  local svc list=("$@")
  ((${#list[@]})) || read -r -a list <<<"$SERVICES"
  for svc in "${list[@]}"; do
    log "---- $(container "$svc") (last 40 lines)"
    docker logs --tail 40 "$(container "$svc")" 2>&1 | sed 's/\(temporary password[^:]*:\).*/\1 <redacted>/' || true
  done
}

cmd_stop() {
  local svc ids=""
  # Only the selected services' containers (other pilothouse-ci-* containers are left alone).
  for svc in $SERVICES; do
    ids+=" $(docker ps -aq --filter label=io.github.pilothouse.ci=1 --filter "name=^$(container "$svc")\$")"
  done
  ids="$(echo $ids)"
  if [[ -n "$ids" ]]; then
    # shellcheck disable=SC2086 # word splitting of container ids is intended
    docker rm -f -v $ids >/dev/null
    log "removed $(wc -w <<<"$ids" | tr -d ' ') container(s) and their volumes"
  else
    log "nothing to remove"
  fi
  rm -f "$ENV_FILE"
}

case "${1:-start}" in
  start) cmd_start ;;
  env) cmd_bootstrap ;;
  logs) shift; cmd_logs "$@" ;;
  stop) cmd_stop ;;
  -h|--help|help) sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//' ;;
  *) die "unknown command '$1' (start | env | logs | stop)" ;;
esac
