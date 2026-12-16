#!/bin/bash
# Prepare a freshly flashed DietPi SD card so it installs balenaSound by itself on first boot.
#   ./prepare-sd.sh /Volumes/<boot-partition> [settings-file]
# Flash DietPi first (Raspberry Pi Imager / balenaEtcher), leave the card inserted, then run this.
# Settings file: copy balena-sound.conf.example, fill it in. Default: ./balena-sound.conf
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
INTERACTIVE=0
if [[ "${1:-}" == "--interactive" ]]; then
  INTERACTIVE=1
  shift
fi
BOOT="${1:?Usage: prepare-sd.sh [--interactive] /Volumes/<boot-partition> [settings-file]}"

[[ -f "$BOOT/dietpi.txt" ]] || { echo "$BOOT does not look like a DietPi boot partition (no dietpi.txt)" >&2; exit 1; }

if (( INTERACTIVE )); then
  [[ $# -eq 1 ]] || { echo "Do not supply a settings file with --interactive" >&2; exit 1; }
  [[ -t 0 && -t 1 ]] || { echo "--interactive requires a terminal" >&2; exit 1; }
  CONF="$(mktemp "${TMPDIR:-/tmp}/balena-sound-conf.XXXXXX")"
  chmod 600 "$CONF"
  trap 'rm -f "$CONF"' EXIT

  ask() {
    local label="$1" default="$2"
    read -r -p "$label [$default]: " ANSWER
    ANSWER="${ANSWER:-$default}"
  }
  ask_secret() {
    local label="$1"
    read -r -s -p "$label (leave blank to skip): " ANSWER
    printf '\n'
  }
  yes_no() {
    local label="$1" default="$2" reply
    while true; do
      read -r -p "$label [$default]: " reply
      reply="${reply:-$default}"
      case "$reply" in
        [Yy]|[Yy][Ee][Ss]) ANSWER=1; return ;;
        [Nn]|[Nn][Oo]) ANSWER=0; return ;;
        *) echo "Please answer y or n." ;;
      esac
    done
  }
  save_value() { printf '%s=%s\n' "$1" "$2" >> "$CONF"; }

  echo "Interactive DietPi SD-card setup. Press Enter to accept a default; optional values can be left blank."
  ask "GitHub release repository (owner/repo)" "dinpin/balena-sound"; save_value UPDATE_REPO "$ANSWER"
  yes_no "Enable automatic updates (checked about every 6 hours)" y; save_value UPDATE_AUTO "$ANSWER"
  ask "Device hostname" "balenasound"; save_value HOSTNAME_NEW "$ANSWER"
  ask "Advertised sound device name" "$ANSWER"; save_value SOUND_DEVICE_NAME "$ANSWER"
  ask "Timezone (e.g. Europe/London; blank to leave unchanged)" ""; [[ -n "$ANSWER" ]] && save_value TIMEZONE "$ANSWER"

  read -r -p "SSH public key (paste one line; leave blank to skip): " ANSWER
  [[ -n "$ANSWER" ]] && save_value SSH_PUBKEY "$ANSWER"
  ask_secret "Root password (optional)"
  [[ -n "$ANSWER" ]] && save_value ROOT_PASSWORD "$ANSWER"

  yes_no "Will this Pi connect to Wi-Fi? (credentials are saved to the SD card)" n
  if [[ "$ANSWER" == 1 ]]; then
    ask "Wi-Fi SSID" ""
    [[ -n "$ANSWER" ]] || { echo "Wi-Fi SSID cannot be blank when Wi-Fi setup is enabled." >&2; exit 1; }
    save_value WIFI_SSID "$ANSWER"
    ask_secret "Wi-Fi password (blank for an open network)"
    save_value WIFI_KEY "$ANSWER"
    ask "Wi-Fi country code" "GB"; save_value WIFI_COUNTRY "$ANSWER"
  fi

  while true; do
    ask "Sound mode (MULTI_ROOM, MULTI_ROOM_CLIENT, STANDALONE)" "MULTI_ROOM"
    case "$ANSWER" in MULTI_ROOM|MULTI_ROOM_CLIENT|STANDALONE) break ;; *) echo "Choose one of the listed modes." ;; esac
  done
  save_value SOUND_MODE "$ANSWER"
  while true; do
    ask "Fixed multiroom master IP (blank for automatic election)" ""
    if [[ -z "$ANSWER" ]]; then
      break
    fi
    if [[ "$ANSWER" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]; then
      valid_ip=1
      IFS=. read -r -a octets <<< "$ANSWER"
      for octet in "${octets[@]}"; do
        (( 10#$octet <= 255 )) || valid_ip=0
      done
      if (( valid_ip )); then break; fi
    fi
    echo "Enter a valid IPv4 address, or leave blank for automatic election."
  done
  [[ -n "$ANSWER" ]] && save_value SOUND_MULTIROOM_MASTER "$ANSWER"
  while true; do
    ask "Sound volume (0-100)" "100"
    if [[ "$ANSWER" =~ ^[0-9]+$ ]] && (( ANSWER <= 100 )); then break; fi
    echo "Enter a whole number from 0 to 100."
  done
  save_value SOUND_VOLUME "$ANSWER"
  ask "Audio output (e.g. usb, hdmi; blank for automatic)" ""; [[ -n "$ANSWER" ]] && save_value AUDIO_OUTPUT "$ANSWER"
  ask_secret "Soloist API key (optional)"
  [[ -n "$ANSWER" ]] && save_value SOLOIST_API_KEY "$ANSWER"
  ask "Installer options (optional, e.g. --skip plex)" ""; [[ -n "$ANSWER" ]] && save_value INSTALL_ARGS "$ANSWER"

  echo ""
  echo "Setup values collected (secrets are not shown)."
  read -r -p "Write setup to the SD card? [y/N]: " ANSWER
  [[ "$ANSWER" == [Yy] || "$ANSWER" == [Yy][Ee][Ss] ]] || { echo "Cancelled."; exit 1; }
else
  CONF="${2:-$HERE/balena-sound.conf}"
  [[ -f "$CONF" ]] || { echo "Missing settings file $CONF (copy balena-sound.conf.example, or use --interactive)" >&2; exit 1; }
fi
# Parse KEY=value literally (never executed): keys/passwords may contain | $ & spaces quotes
while IFS= read -r line || [[ -n "$line" ]]; do
  line="${line%$'\r'}"
  [[ "$line" =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]] || continue
  k="${BASH_REMATCH[1]}"; v="${BASH_REMATCH[2]}"
  if [[ "$v" =~ ^\"(.*)\"$ || "$v" =~ ^\'(.*)\'$ ]]; then v="${BASH_REMATCH[1]}"; fi
  export "$k=$v"
done < "$CONF"

# Replace "<prefix><value>" lines literally (awk ENVIRON: no sed/regex escaping problems).
# Matches the key even when commented out ("#KEY="). Appends if absent.
set_line() {   # set_line <file> <key-with-=> <new-value> [allow-comment: 1|0]
  local f="$1"
  K="$2" V="$3" C="${4:-0}" awk '
    BEGIN { k = ENVIRON["K"]; v = ENVIRON["V"]; c = ENVIRON["C"]; done = 0 }
    !done && (index($0, k) == 1 || (c == "1" && index($0, "#" k) == 1)) { print k v; done = 1; next }
    { print }
    END { if (!done) print k v }' "$f" > "$f.new" && mv "$f.new" "$f"
}
dt() { set_line "$BOOT/dietpi.txt" "$1=" "$2" 1; }

dt AUTO_SETUP_AUTOMATED 1
dt AUTO_SETUP_ACCEPT_LICENSE 1
dt SURVEY_OPTED_IN 0
dt AUTO_SETUP_CUSTOM_SCRIPT_EXEC 0     # 0 = run /boot/Automation_Custom_Script.sh
dt AUTO_SETUP_NET_HOSTNAME "${HOSTNAME_NEW:-balenasound}"
[[ -n "${TIMEZONE:-}" ]] && dt AUTO_SETUP_TIMEZONE "$TIMEZONE"
[[ -n "${SSH_PUBKEY:-}" ]] && dt AUTO_SETUP_SSH_PUBKEY "$SSH_PUBKEY"
[[ -n "${ROOT_PASSWORD:-}" ]] && dt AUTO_SETUP_GLOBAL_PASSWORD "$ROOT_PASSWORD"
# zram swap: protects a 512 MB board while apt/AirPlay build run
dt AUTO_SETUP_SWAPFILE_SIZE 1

if [[ -n "${WIFI_SSID:-}" ]]; then
  [[ -f "$BOOT/dietpi-wifi.txt" ]] || { echo "No dietpi-wifi.txt on the card; set up Wi-Fi manually" >&2; exit 1; }
  grep -q 'aWIFI_SSID\[0\]' "$BOOT/dietpi-wifi.txt" && grep -q 'aWIFI_KEY\[0\]' "$BOOT/dietpi-wifi.txt" || {
    echo "Unexpected dietpi-wifi.txt format; edit it by hand (SSID/key in slot 0)" >&2; exit 1; }
  [[ "$WIFI_SSID$WIFI_KEY" != *\'* ]] || { echo "Single quotes in the Wi-Fi name/password are not supported here; edit dietpi-wifi.txt by hand" >&2; exit 1; }
  set_line "$BOOT/dietpi-wifi.txt" "aWIFI_SSID[0]=" "'$WIFI_SSID'"
  set_line "$BOOT/dietpi-wifi.txt" "aWIFI_KEY[0]=" "'${WIFI_KEY:-}'"
  dt AUTO_SETUP_NET_WIFI_ENABLED 1
  dt AUTO_SETUP_NET_WIFI_COUNTRY_CODE "${WIFI_COUNTRY:-GB}"
fi
rm -f "$BOOT"/*.bak

# the provisioning script and its settings (the script deletes the settings after use)
cp "$HERE/firstboot.sh" "$BOOT/Automation_Custom_Script.sh"
cp "$CONF" "$BOOT/balena-sound.conf"
chmod 600 "$BOOT/balena-sound.conf" 2>/dev/null || true

echo "Done. Eject the card, put it in the Pi and power on."
echo "First boot takes a while (DietPi setup + install, AirPlay 2 build on a Zero 2 W: ~30-60 min)."
echo "Progress: ssh root@<host>  then  tail -f /var/log/balena-sound-firstboot.log"
