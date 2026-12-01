#!/bin/bash
# Push changes to a fleet of DietPi balenaSound devices over SSH (LAN, VPN/Tailscale, or any
# host reachable via ~/.ssh/config incl. ProxyJump). Devices that are offline are skipped and
# reported, so you can re-run later (or let them pull with balena-sound-update.timer).
#
#   fleet.sh bootstrap <host> [settings-file]   # first install on a running Pi, fully automatic
#   fleet.sh status
#   fleet.sh push <tarball> [--canary host] [--batch N]
#   fleet.sh rollback [host]
#   fleet.sh push-config                 # send fleet.env (SOLOIST_API_KEY, SOUND_MODE, ...) to all
#   fleet.sh set KEY=value [host]        # edit one variable in balena-sound.env and restart
#   fleet.sh set LOCAL_KEY=value <host>  # same, but in that device's local.env (e.g. LOCAL_SOUND_MODE)
#   fleet.sh restart <service> [host]    # e.g. spotify, airplay, multiroom-server
#   fleet.sh logs <host> <service> [lines]
#
# Files (next to this script, or set FLEET_DIR): hosts.txt  "host[,label]" per line, # comments
#                                                 fleet.env  gitignored, never committed
set -uo pipefail

DIR="${FLEET_DIR:-$(cd "$(dirname "$0")" && pwd)}"
HOSTS_FILE="${HOSTS_FILE:-$DIR/hosts.txt}"
FLEET_ENV="${FLEET_ENV:-$DIR/fleet.env}"
SSH_USER="${SSH_USER:-root}"
SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new)

hosts() { sed -e 's/#.*//' -e 's/,.*//' -e 's/[[:space:]]//g' "$HOSTS_FILE" | grep -v '^$'; }
rssh() { local h="$1"; shift; ssh "${SSH_OPTS[@]}" "$SSH_USER@$h" "$@"; }
die() { echo "$*" >&2; exit 1; }
[[ -f "$HOSTS_FILE" ]] || die "Missing $HOSTS_FILE (copy hosts.example)"

targets() { if [[ -n "${1:-}" ]]; then echo "$1"; else hosts; fi; }

# run <host> -> prints result line, returns status
update_host() {
  local h="$1" tarball="$2" name
  name="$(basename "$tarball")"
  scp "${SSH_OPTS[@]}" -q "$tarball" "$tarball.sha256" "$SSH_USER@$h:/tmp/" || return 3
  rssh "$h" "/opt/balena-sound/update.sh --file /tmp/$name; rc=\$?; rm -f /tmp/$name /tmp/$name.sha256; exit \$rc"
}

cmd_status() {
  local h
  for h in $(hosts); do
    rssh "$h" '/opt/balena-sound/update.sh --status' 2>/dev/null || echo "{\"host\":\"$h\",\"version\":\"?\",\"health\":\"UNREACHABLE\"}"
  done | { command -v jq >/dev/null && jq -r '"\(.host)\t\(.version)\t\(.health)"' || cat; } | column -t -s $'\t'
}

cmd_push() {
  local tarball="${1:-}" canary="" batch=2 h failed=() skipped=() n=0
  shift || true
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --canary) canary="$2"; shift 2 ;;
      --batch) batch="$2"; shift 2 ;;
      *) die "Unknown option $1" ;;
    esac
  done
  [[ -f "$tarball" && -f "$tarball.sha256" ]] || die "Need <tarball> and <tarball>.sha256 (make-release.sh)"

  if [[ -n "$canary" ]]; then
    echo "==> Canary: $canary"
    update_host "$canary" "$tarball" || die "Canary failed (rc=$?), aborting. Nothing else was touched."
  fi

  echo "==> Rolling out in batches of $batch"
  local pids=() hs=()
  for h in $(hosts); do
    [[ "$h" == "$canary" ]] && continue
    ( update_host "$h" "$tarball" ) > "/tmp/fleet-$h.log" 2>&1 &
    pids+=($!); hs+=("$h"); n=$((n + 1))
    if (( ${#pids[@]} >= batch )); then
      for i in "${!pids[@]}"; do
        if wait "${pids[$i]}"; then echo "  ok      ${hs[$i]}"
        else rc=$?; [[ $rc -eq 3 ]] && skipped+=("${hs[$i]}") || failed+=("${hs[$i]}"); echo "  FAILED  ${hs[$i]} (rc=$rc, /tmp/fleet-${hs[$i]}.log)"; fi
      done
      pids=(); hs=()
      # abort the rollout if a batch had a failure that was rolled back
      (( ${#failed[@]} )) && die "Stopping rollout after failure(s): ${failed[*]}"
    fi
  done
  for i in "${!pids[@]}"; do
    if wait "${pids[$i]}"; then echo "  ok      ${hs[$i]}"
    else rc=$?; [[ $rc -eq 3 ]] && skipped+=("${hs[$i]}") || failed+=("${hs[$i]}"); echo "  FAILED  ${hs[$i]} (rc=$rc, /tmp/fleet-${hs[$i]}.log)"; fi
  done
  (( ${#skipped[@]} )) && echo "Unreachable (retry later): ${skipped[*]}"
  (( ${#failed[@]} )) && die "Failed: ${failed[*]}"
  echo "Done."
}

cmd_rollback() { local h; for h in $(targets "${1:-}"); do echo "== $h"; rssh "$h" '/opt/balena-sound/update.sh --rollback'; done; }

cmd_push_config() {
  [[ -f "$FLEET_ENV" ]] || die "Missing $FLEET_ENV (copy fleet.env.example)"
  local h
  for h in $(hosts); do
    echo "== $h"
    scp "${SSH_OPTS[@]}" -q "$FLEET_ENV" "$SSH_USER@$h:/etc/balena-sound/balena-sound.env" \
      && rssh "$h" 'chmod 600 /etc/balena-sound/balena-sound.env && systemctl restart balena-sound.target' \
      || echo "   skipped (unreachable)"
  done
}

cmd_set() {
  local kv="${1:-}" key val h
  [[ "$kv" == *=* ]] || die "Usage: set KEY=value [host]"
  key="${kv%%=*}"; val="${kv#*=}"
  [[ "$key" =~ ^[A-Z0-9_]+$ ]] || die "Bad variable name"
  # LOCAL_<NAME> writes <NAME> to the per-device local.env (use with a host), else the fleet-wide file
  local file=balena-sound.env
  if [[ "$key" == LOCAL_* ]]; then key="${key#LOCAL_}"; file=local.env; fi
  [[ "$key" != SOUND_MODE || "$val" =~ ^(MULTI_ROOM|MULTI_ROOM_CLIENT|STANDALONE)$ ]] || die "Invalid SOUND_MODE"
  for h in $(targets "${2:-}"); do
    echo "== $h"
    # key/value are passed via stdin-safe printf %q to avoid shell injection on the device
    rssh "$h" "f=/etc/balena-sound/$file; touch \$f; grep -v '^#\\?$key=' \$f > \$f.new; printf '%s\\n' $(printf %q "$key=$val") >> \$f.new; mv \$f.new \$f; chmod 600 \$f; systemctl restart balena-sound.target" \
      || echo "   skipped (unreachable)"
  done
}

cmd_restart() {
  local svc="${1:-}" h
  [[ "$svc" =~ ^[a-z-]+$ ]] || die "Usage: restart <service> [host]"
  for h in $(targets "${2:-}"); do echo "== $h"; rssh "$h" "systemctl restart balena-sound-$svc.service" || echo "   skipped"; done
}

# Install on a Pi that is already running DietPi/Debian and reachable over SSH.
#   fleet.sh bootstrap <host> [settings-file] [--tarball <file>]
# Settings default to ../provision/balena-sound.conf; the device name defaults to the host's name.
cmd_bootstrap() {
  local h="${1:?Usage: bootstrap <host> [settings-file] [--tarball file]}" conf="" tarball="" short
  shift
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --tarball) tarball="${2:?}"; shift 2 ;;
      *) conf="$1"; shift ;;
    esac
  done
  conf="${conf:-$DIR/../provision/balena-sound.conf}"
  [[ -f "$conf" ]] || die "Missing settings file $conf (copy provision/balena-sound.conf.example)"
  short="${h%%.*}"
  local tmp; tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' RETURN
  cp "$conf" "$tmp/balena-sound.conf"
  # per-device name unless the settings file sets one
  grep -q '^SOUND_DEVICE_NAME=.' "$tmp/balena-sound.conf" || echo "SOUND_DEVICE_NAME=$short" >> "$tmp/balena-sound.conf"
  scp "${SSH_OPTS[@]}" -q "$DIR/../provision/firstboot.sh" "$tmp/balena-sound.conf" "$SSH_USER@$h:/tmp/" || die "Cannot reach $h"
  local env="BS_CONF=/tmp/balena-sound.conf"
  if [[ -n "$tarball" ]]; then
    scp "${SSH_OPTS[@]}" -q "$tarball" "$tarball.sha256" "$SSH_USER@$h:/tmp/" || die "Cannot copy tarball"
    env="$env BS_TARBALL=/tmp/$(basename "$tarball")"
  fi
  echo "==> Bootstrapping $h (AirPlay 2 build can take 30+ min on a Zero 2 W; log: /var/log/balena-sound-firstboot.log)"
  # nohup: survives a dropped SSH session. Clear the log first so a re-run can't match an old result.
  rssh "$h" ": > /var/log/balena-sound-firstboot.log; nohup env $env bash /tmp/firstboot.sh >/dev/null 2>&1 &" || die "Failed to start"
  local seen=0 out total rc=1
  while true; do
    sleep 10
    # ssh may drop for a moment while services restart: just retry
    out="$(rssh "$h" 'cat /var/log/balena-sound-firstboot.log' 2>/dev/null)" || continue
    total=$(wc -l <<<"$out")
    if (( total > seen )); then sed -n "$((seen + 1)),${total}p" <<<"$out"; seen=$total; fi
    if grep -q 'provisioning done' <<<"$out"; then rc=0; break; fi
    if grep -qE 'install.sh failed|^Missing |Checksum mismatch|No dietpi release|Download failed' <<<"$out"; then break; fi
  done
  rssh "$h" "rm -f /tmp/balena-sound.conf /tmp/firstboot.sh" || true
  [[ $rc -eq 0 ]] || die "Bootstrap of $h failed, see the log above"
  grep -qx "$h" <(hosts) || echo "$h" >> "$HOSTS_FILE"
  echo "==> $h is up"
}

cmd_logs() { rssh "${1:?host}" "journalctl -u balena-sound-${2:?service}.service -n ${3:-100} --no-pager"; }

case "${1:-}" in
  status) cmd_status ;;
  push) shift; cmd_push "$@" ;;
  rollback) shift; cmd_rollback "$@" ;;
  push-config) cmd_push_config ;;
  set) shift; cmd_set "$@" ;;
  restart) shift; cmd_restart "$@" ;;
  logs) shift; cmd_logs "$@" ;;
  bootstrap) shift; cmd_bootstrap "$@" ;;
  *) sed -n 2,14p "$0"; exit 1 ;;
esac
