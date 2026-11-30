#!/bin/bash
# Push changes to a fleet of DietPi balenaSound devices over SSH (LAN, VPN/Tailscale, or any
# host reachable via ~/.ssh/config incl. ProxyJump). Devices that are offline are skipped and
# reported, so you can re-run later (or let them pull with balena-sound-update.timer).
#
#   fleet.sh status
#   fleet.sh push <tarball> [--canary host] [--batch N]
#   fleet.sh rollback [host]
#   fleet.sh push-config                 # send fleet.env (SOLOIST_API_KEY, SOUND_MODE, ...) to all
#   fleet.sh set KEY=value [host]        # edit one variable in balena-sound.env and restart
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
  for h in $(targets "${2:-}"); do
    echo "== $h"
    # key/value are passed via stdin-safe printf %q to avoid shell injection on the device
    rssh "$h" "f=/etc/balena-sound/balena-sound.env; grep -v '^#\\?$key=' \$f > \$f.new; printf '%s\\n' $(printf %q "$key=$val") >> \$f.new; mv \$f.new \$f; chmod 600 \$f; systemctl restart balena-sound.target" \
      || echo "   skipped (unreachable)"
  done
}

cmd_restart() {
  local svc="${1:-}" h
  [[ "$svc" =~ ^[a-z-]+$ ]] || die "Usage: restart <service> [host]"
  for h in $(targets "${2:-}"); do echo "== $h"; rssh "$h" "systemctl restart balena-sound-$svc.service" || echo "   skipped"; done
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
  *) sed -n 2,14p "$0"; exit 1 ;;
esac
