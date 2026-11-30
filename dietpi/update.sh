#!/bin/bash
# Device-side updater for balenaSound on DietPi. Used both by the opt-in timer (pull) and by
# fleet.sh over SSH (push). Verifies the checksum, deploys, restarts, health-checks and
# rolls back automatically if the new version is unhealthy.
#
#   update.sh --file /tmp/balena-sound-dietpi-X.tar.gz   # push: sha256 read from <file>.sha256
#   update.sh --check                                    # pull: update if a newer release exists
#   update.sh --rollback                                 # go back to the previous version
#   update.sh --status                                   # print version + health as JSON
#
# Pull channel: /etc/balena-sound/update.conf  ->  UPDATE_REPO=owner/repo  (GitHub releases)
set -euo pipefail

STATE=/var/lib/balena-sound
ROOT=/opt/balena-sound
ETC=/etc/balena-sound
LOCK=/run/balena-sound-update.lock

log() { echo "[update] $*"; }
current_version() { cat "$ROOT/VERSION" 2>/dev/null || echo none; }

enabled_units() {
  systemctl list-unit-files 'balena-sound-*.service' --state=enabled --no-legend | awk '{print $1}'
}

# Healthy = supervisor answers /ping and every enabled unit is active (oneshots count as active)
health() {
  local port unit bad=()
  port="$(grep -oP '^SOUND_SUPERVISOR_PORT=\K.*' "$ETC/balena-sound.env" "$ETC/local.env" 2>/dev/null | tail -n1)"
  curl -fsS --max-time 3 "http://127.0.0.1:${port:-80}/ping" >/dev/null 2>&1 || bad+=(supervisor-ping)
  while read -r unit; do
    [[ -z "$unit" ]] && continue
    # plugins that deliberately exit 0 (disabled via SOUND_DISABLE_*, or wrong mode) are fine
    if ! systemctl is-active --quiet "$unit"; then
      [[ "$(systemctl show -p Result --value "$unit")" == "success" && \
         "$(systemctl show -p ActiveState --value "$unit")" == "inactive" ]] || bad+=("$unit")
    fi
  done < <(enabled_units)
  if ((${#bad[@]})); then echo "${bad[*]}"; return 1; fi
}

wait_healthy() {
  local out
  for _ in $(seq 1 24); do   # up to ~2 minutes (Zero 2 W boots slowly)
    sleep 5
    out="$(health)" && return 0
  done
  log "unhealthy: $out"
  return 1
}

apply() {   # apply <extracted release dir>
  local dir="$1"
  systemctl stop balena-sound.target || true
  "$dir/deploy.sh"
  systemctl start balena-sound.target
}

do_status() {
  local h="ok"
  health >/dev/null 2>&1 || h="$(health 2>&1 || true)"
  printf '{"host":"%s","version":"%s","health":"%s"}\n' "$(hostname)" "$(current_version)" "$h"
}

do_update() {   # do_update <tarball>
  local tarball="$1" want have tmp new
  if [[ -f "$tarball.sha256" ]]; then
    want="$(awk '{print $1}' "$tarball.sha256")"
    have="$(sha256sum "$tarball" | awk '{print $1}')"
    [[ "$want" == "$have" ]] || { log "checksum mismatch, aborting"; exit 1; }
  else
    log "no .sha256 next to the tarball, refusing to install"; exit 1
  fi

  tmp="$(mktemp -d "$STATE/.update.XXXXXX")"
  tar -C "$tmp" -xzf "$tarball"
  new="$tmp/balena-sound-dietpi"
  log "$(current_version) -> $(cat "$new/VERSION")"
  if [[ "$(current_version)" == "$(cat "$new/VERSION")" && -z "${FORCE:-}" ]]; then
    log "already up to date"; rm -rf "$tmp"; return 0
  fi

  # keep the running release as rollback target
  rm -rf "$STATE/previous"
  if [[ -d "$STATE/current" ]]; then mv "$STATE/current" "$STATE/previous"; fi
  mv "$new" "$STATE/current"; rm -rf "$tmp"

  apply "$STATE/current"
  if wait_healthy; then
    log "update successful"
  else
    log "ROLLING BACK"
    if [[ -d "$STATE/previous" ]]; then
      apply "$STATE/previous"
      rm -rf "$STATE/current"; mv "$STATE/previous" "$STATE/current"
    fi
    exit 2
  fi
}

do_rollback() {
  [[ -d "$STATE/previous" ]] || { log "no previous version"; exit 1; }
  apply "$STATE/previous"
  rm -rf "$STATE/failed"; mv "$STATE/current" "$STATE/failed" 2>/dev/null || true
  mv "$STATE/previous" "$STATE/current"
  wait_healthy && log "rolled back to $(current_version)"
}

do_check() {
  # shellcheck disable=SC1091
  [[ -f "$ETC/update.conf" ]] && source "$ETC/update.conf"
  [[ -n "${UPDATE_REPO:-}" ]] || { log "UPDATE_REPO not set in $ETC/update.conf"; exit 1; }
  local api asset tmp
  api="https://api.github.com/repos/$UPDATE_REPO/releases/latest"
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' RETURN
  asset="$(curl -fsSL "$api" | jq -r '.assets[].browser_download_url | select(test("balena-sound-dietpi-.*\\.tar\\.gz$"))' | head -n1)"
  [[ -n "$asset" ]] || { log "no release asset found in $UPDATE_REPO"; exit 1; }
  curl -fsSL -o "$tmp/$(basename "$asset")" "$asset"
  curl -fsSL -o "$tmp/$(basename "$asset").sha256" "$asset.sha256"
  do_update "$tmp/$(basename "$asset")"
}

MODE=""; FILE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --file) MODE="file"; FILE="$2"; shift 2 ;;
    --check) MODE=check; shift ;;
    --rollback) MODE=rollback; shift ;;
    --status) MODE=status; shift ;;
    --force) FORCE=1; shift ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

[[ $EUID -eq 0 ]] || { echo "Run as root." >&2; exit 1; }
mkdir -p "$STATE"
if [[ "$MODE" == status ]]; then do_status; exit 0; fi
exec 9>"$LOCK"; flock -n 9 || { log "another update is running"; exit 1; }

case "$MODE" in
  file) do_update "$FILE" ;;
  check) do_check ;;
  rollback) do_rollback ;;
  *) echo "Usage: update.sh --file <tarball> | --check | --rollback | --status [--force]" >&2; exit 1 ;;
esac
