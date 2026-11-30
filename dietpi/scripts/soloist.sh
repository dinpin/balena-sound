#!/bin/bash
# Native port of plugins/soloist/entrypoint.sh (state in /var/lib/balena-sound/soloist instead of /data)
set -u
# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"

case "$(dpkg --print-architecture 2>/dev/null || uname -m)" in
  amd64|x86_64) ARCH=x86_64 ;;
  arm64|aarch64) ARCH=arm64 ;;
  armhf|armel|armv7l|armv6l|armv8l) ARCH=arm32 ;;
  *) echo "Unsupported architecture" >&2; exit 1 ;;
esac

URL="https://soloist-builds.spotifycdn.com/soloist_release_${ARCH}.tar.gz"
DATA=/var/lib/balena-sound/soloist
BIN=$DATA/bin/soloist
export STATE_DIRECTORY=$DATA/state CACHE_DIRECTORY=$DATA/cache

if [ -z "${SOLOIST_API_KEY:-}" ]; then
  echo "SOLOIST_API_KEY must be configured in /etc/balena-sound/balena-sound.env." >&2
  exit 1
fi

mkdir -p "$DATA/bin" "$STATE_DIRECTORY" "$CACHE_DIRECTORY"

fetch() {
  local tmp candidate rc=1
  tmp=$(mktemp -d "$DATA/.soloist-download.XXXXXX") || return 1
  if curl -fsSL -o "$tmp/soloist.tar.gz" "$URL" && tar -xzf "$tmp/soloist.tar.gz" -C "$tmp"; then
    candidate=$(find "$tmp" -type f -name soloist -perm -111 | head -n 1)
    if [ -z "$candidate" ]; then
      echo "Soloist archive did not contain an executable named soloist" >&2
    elif "$candidate" --version >/dev/null 2>&1; then
      mv "$candidate" "$BIN.new" && mv "$BIN.new" "$BIN" && rc=0
    else
      echo "Downloaded Soloist binary cannot start (wrong architecture or missing libraries)" >&2
      ldd "$candidate" >&2 || true
    fi
  else
    echo "Failed to download or extract $URL" >&2
  fi
  rm -rf "$tmp"
  return $rc
}

[ -x "$BIN" ] || fetch || { echo "Unable to download Soloist." >&2; exit 1; }

case "${SOLOIST_VERBOSE:-false}" in
  1|[Tt][Rr][Uu][Ee]|[Yy][Ee][Ss]|[Oo][Nn]) set -- --verbose ;;
  *) set -- ;;
esac

wait_for_pulse 60

# Same loop as the balena image: run up to 45 days, then refresh the binary and restart
while true; do
  code=0
  timeout 3888000 "$BIN" \
    --device-name "$SOUND_DEVICE_NAME" \
    --api-key "$SOLOIST_API_KEY" \
    --initial-volume "${SOUND_VOLUME:-100}" \
    "$@" || code=$?

  fetch || echo "Soloist update failed; keeping the existing binary." >&2
  echo "Soloist exited with code $code; restarting in 5 seconds."
  sleep 5
done
