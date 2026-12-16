#!/bin/bash
# Self-contained provisioning: download the latest balenaSound release, install it, apply
# settings, start it. Used two ways, same script:
#   1. DietPi first boot: prepare-sd.sh copies it to /boot/Automation_Custom_Script.sh
#   2. Existing Pi:       fleet.sh bootstrap <host>   (runs it over SSH)
# Settings come from a KEY=value file (default /boot/balena-sound.conf, override with BS_CONF).
# Optional BS_TARBALL=/path/to/balena-sound-dietpi-X.tar.gz(+.sha256) installs a local release.
set -uo pipefail

# /var/log may be tmpfs on DietPi, so keep the authoritative log on persistent storage.
PERSISTENT_LOG=/var/lib/balena-sound-firstboot.log
mkdir -p /var/lib
if [[ -e /var/log/balena-sound-firstboot.log && ! -L /var/log/balena-sound-firstboot.log ]]; then
  cat /var/log/balena-sound-firstboot.log >> "$PERSISTENT_LOG"
  rm -f /var/log/balena-sound-firstboot.log
fi
touch "$PERSISTENT_LOG"
chmod 600 "$PERSISTENT_LOG"
ln -sfn "$PERSISTENT_LOG" /var/log/balena-sound-firstboot.log
exec > >(tee -a "$PERSISTENT_LOG") 2>&1
echo "=== balenaSound provisioning $(date -Is) ==="

# DietPi may mount the SD boot partition at /boot or /boot/firmware, depending on image.
if [[ -z "${BS_CONF:-}" ]]; then
  if [[ -f /boot/balena-sound.conf ]]; then
    BS_CONF=/boot/balena-sound.conf
  elif [[ -f /boot/firmware/balena-sound.conf ]]; then
    BS_CONF=/boot/firmware/balena-sound.conf
  else
    BS_CONF=/boot/balena-sound.conf
  fi
fi
[[ -f "$BS_CONF" ]] || { echo "Missing $BS_CONF (checked /boot and /boot/firmware)"; exit 1; }
KEYS=()
# Parse KEY=value literally (never executed): keys/passwords may contain | $ & spaces quotes
while IFS= read -r line || [[ -n "$line" ]]; do
  line="${line%$'\r'}"
  [[ "$line" =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]] || continue
  k="${BASH_REMATCH[1]}"; v="${BASH_REMATCH[2]}"
  if [[ "$v" =~ ^\"(.*)\"$ || "$v" =~ ^\'(.*)\'$ ]]; then v="${BASH_REMATCH[1]}"; fi
  export "$k=$v"
  KEYS+=("$k")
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

# Mode must be valid: a typo would otherwise leave the supervisor in an undefined state
for m in "${SOUND_MODE:-}" "${LOCAL_SOUND_MODE:-}"; do
  case "$m" in ""|MULTI_ROOM|MULTI_ROOM_CLIENT|STANDALONE) ;; *) echo "Invalid SOUND_MODE '$m'"; exit 1 ;; esac
done

# Routing of settings:
#   LOCAL_<NAME>        -> local.env as <NAME>  (this device only, wins over the fleet-wide file)
#   device-specific     -> local.env            (name, output card, input, HA identity)
#   SOUND_* SOLOIST_* AUDIO_* -> balena-sound.env (fleet-wide)
# Everything else in the file (UPDATE_REPO, WIFI_*, INSTALL_ARGS...) is provisioning-only.
for k in "${KEYS[@]}"; do
  v="${!k}"
  [[ -n "$v" ]] || continue
  case "$k" in
    LOCAL_*) set_kv "$LOCALF" "${k#LOCAL_}" "$v" ;;
    SOUND_DEVICE_NAME|AUDIO_OUTPUT|SOUND_ENABLE_SOUNDCARD_INPUT|BALENA_DEVICE_UUID) set_kv "$LOCALF" "$k" "$v" ;;
    SOUND_*|SOLOIST_*|AUDIO_*) set_kv "$ENVF" "$k" "$v" ;;
  esac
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
