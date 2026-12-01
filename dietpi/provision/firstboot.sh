#!/bin/bash
# Self-contained provisioning: download the latest balenaSound release, install it, apply
# settings, start it. Used two ways, same script:
#   1. DietPi first boot: prepare-sd.sh copies it to /boot/Automation_Custom_Script.sh
#   2. Existing Pi:       fleet.sh bootstrap <host>   (runs it over SSH)
# Settings come from a KEY=value file (default /boot/balena-sound.conf, override with BS_CONF).
# Optional BS_TARBALL=/path/to/balena-sound-dietpi-X.tar.gz(+.sha256) installs a local release.
set -uo pipefail

BS_CONF="${BS_CONF:-/boot/balena-sound.conf}"
LOG=/var/log/balena-sound-firstboot.log
exec > >(tee -a "$LOG") 2>&1
echo "=== balenaSound provisioning $(date -Is) ==="

[[ -f "$BS_CONF" ]] || { echo "Missing $BS_CONF"; exit 1; }
# Parse KEY=value literally (never executed): keys/passwords may contain | $ & spaces quotes
while IFS= read -r line || [[ -n "$line" ]]; do
  line="${line%$'\r'}"
  [[ "$line" =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]] || continue
  k="${BASH_REMATCH[1]}"; v="${BASH_REMATCH[2]}"
  if [[ "$v" =~ ^\"(.*)\"$ || "$v" =~ ^\'(.*)\'$ ]]; then v="${BASH_REMATCH[1]}"; fi
  export "$k=$v"
done < "$BS_CONF"

# KEY=value upsert into an env file (also replaces a commented-out "#KEY=" line)
set_kv() {
  local file="$1" key="$2" val="$3"
  [[ "$val" == *$'\n'* ]] && { echo "Refusing multi-line value for $key"; return 1; }
  touch "$file"
  grep -v -E "^#?${key}=" "$file" > "$file.new" || true
  printf '%s=%s\n' "$key" "$val" >> "$file.new"
  mv "$file.new" "$file"
  chmod 600 "$file"
}

# Network may still be coming up on first boot
for _ in $(seq 1 60); do curl -fsS --max-time 5 -o /dev/null https://api.github.com && break; sleep 5; done

apt-get update -qq
apt-get install -y -qq --no-install-recommends curl ca-certificates jq >/dev/null

WORK="$(mktemp -d /var/tmp/bs-provision.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

if [[ -n "${BS_TARBALL:-}" ]]; then
  cp "$BS_TARBALL" "$BS_TARBALL.sha256" "$WORK/"
  TARBALL="$WORK/$(basename "$BS_TARBALL")"
else
  : "${UPDATE_REPO:?UPDATE_REPO (owner/repo with a published dietpi release) must be set in $BS_CONF}"
  URL="$(curl -fsSL "https://api.github.com/repos/$UPDATE_REPO/releases?per_page=30" |
    jq -r '[.[].assets[] | select(.name | test("^balena-sound-dietpi-.*\\.tar\\.gz$"))][0].browser_download_url')"
  [[ -n "$URL" && "$URL" != null ]] || { echo "No dietpi release asset found in $UPDATE_REPO"; exit 1; }
  TARBALL="$WORK/$(basename "$URL")"
  curl -fsSL -o "$TARBALL" "$URL" && curl -fsSL -o "$TARBALL.sha256" "$URL.sha256" || { echo "Download failed"; exit 1; }
fi

want="$(awk '{print $1}' "$TARBALL.sha256")"
have="$(sha256sum "$TARBALL" | awk '{print $1}')"
[[ "$want" == "$have" ]] || { echo "Checksum mismatch"; exit 1; }

tar -C "$WORK" -xzf "$TARBALL"
cd "$WORK/balena-sound-dietpi" || exit 1
echo "Installing release $(cat VERSION)"
# shellcheck disable=SC2086
./install.sh ${INSTALL_ARGS:-} || { echo "install.sh failed"; exit 1; }

ENVF=/etc/balena-sound/balena-sound.env
LOCALF=/etc/balena-sound/local.env
for k in SOLOIST_API_KEY SOLOIST_VERBOSE SOUND_MODE SOUND_VOLUME SOUND_INPUT_LATENCY SOUND_OUTPUT_LATENCY \
         SOUND_MULTIROOM_LATENCY SOUND_MULTIROOM_MASTER SOUND_SUPERVISOR_PORT \
         SOUND_DISABLE_AIRPLAY SOUND_DISABLE_BLUETOOTH SOUND_DISABLE_PLEX; do
  [[ -n "${!k:-}" ]] && set_kv "$ENVF" "$k" "${!k}"
done
for k in SOUND_DEVICE_NAME AUDIO_OUTPUT SOUND_ENABLE_SOUNDCARD_INPUT BALENA_DEVICE_UUID; do
  [[ -n "${!k:-}" ]] && set_kv "$LOCALF" "$k" "${!k}"
done

# Self-updates from GitHub releases (default on when UPDATE_REPO is set; UPDATE_AUTO=0 to opt out)
if [[ -n "${UPDATE_REPO:-}" ]]; then
  echo "UPDATE_REPO=$UPDATE_REPO" > /etc/balena-sound/update.conf
  [[ "${UPDATE_AUTO:-1}" == 1 ]] && systemctl enable --now balena-sound-update.timer
fi

# The Wi-Fi password and API key must not stay on the world-readable boot partition
if [[ "$BS_CONF" == /boot/* ]]; then shred -u "$BS_CONF" 2>/dev/null || rm -f "$BS_CONF"; fi

systemctl restart balena-sound.target
echo "=== balenaSound provisioning done ==="
