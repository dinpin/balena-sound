#!/bin/bash
# Prepare a freshly flashed DietPi SD card so it installs balenaSound by itself on first boot.
#   ./prepare-sd.sh /Volumes/<boot-partition> [settings-file]
# Flash DietPi first (Raspberry Pi Imager / balenaEtcher), leave the card inserted, then run this.
# Settings file: copy balena-sound.conf.example, fill it in. Default: ./balena-sound.conf
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
BOOT="${1:?Usage: prepare-sd.sh /Volumes/<boot-partition> [settings-file]}"
CONF="${2:-$HERE/balena-sound.conf}"

[[ -f "$BOOT/dietpi.txt" ]] || { echo "$BOOT does not look like a DietPi boot partition (no dietpi.txt)" >&2; exit 1; }
[[ -f "$CONF" ]] || { echo "Missing settings file $CONF (copy balena-sound.conf.example)" >&2; exit 1; }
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
