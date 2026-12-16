#!/bin/bash
# Replacement for balena's bluetooth-agent: make the Pi discoverable as an A2DP sink and
# auto-accept pairing. Audio itself goes through PulseAudio's bluetooth modules.
# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"
exit_if_disabled BLUETOOTH
wait_for_pulse 60

# bluetoothd needs a moment and the adapter may be soft-blocked
rfkill unblock bluetooth 2>/dev/null || true
for _ in $(seq 1 20); do
  bluetoothctl list 2>/dev/null | grep -q Controller && break
  sleep 1
done

# Set both the BlueZ display alias and the controller's advertised local name. Some
# Bluetooth clients show one property while others show the other.
bluetoothctl system-alias "$SOUND_DEVICE_NAME" >/dev/null 2>&1 || true
btmgmt name "$SOUND_DEVICE_NAME" >/dev/null 2>&1 || true
bluetoothctl power on >/dev/null 2>&1 || true
bluetoothctl discoverable-timeout 0 >/dev/null 2>&1 || true
bluetoothctl pairable on >/dev/null 2>&1 || true
bluetoothctl discoverable on >/dev/null 2>&1 || true

echo "Bluetooth agent ready as '$SOUND_DEVICE_NAME'"
# bt-agent: NoInputNoOutput agent, auto-accepts pairing (-c); stays in foreground
exec /usr/bin/bt-agent -c NoInputNoOutput
