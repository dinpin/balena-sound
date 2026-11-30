#!/bin/bash
# Shared helpers, sourced by the service scripts. Environment comes from the systemd units
# (EnvironmentFile=/etc/balena-sound/{balena-sound,local}.env).

export PULSE_SERVER="${PULSE_SERVER:-tcp:127.0.0.1:4317}"

# Same identity the supervisor uses (balena UUID is 32 hex chars, like machine-id)
if [[ -z "${BALENA_DEVICE_UUID:-}" ]]; then
  BALENA_DEVICE_UUID="$(tr -d '\n' < /etc/machine-id 2>/dev/null || true)"
fi
export BALENA_DEVICE_UUID

# Remember whether the user named the device (snapclient falls back to the UUID otherwise)
[[ -n "${SOUND_DEVICE_NAME:-}" ]] && SOUND_DEVICE_NAME_SET=1
SOUND_DEVICE_NAME="${SOUND_DEVICE_NAME:-$(hostname)}"
export SOUND_DEVICE_NAME SOUND_DEVICE_NAME_SET

# ALSA clients (snapserver, shairport-sync, mpv) go through PulseAudio using a private config,
# so DietPi's own /etc/asound.conf (dietpi-config audio) is left untouched.
export ALSA_CONFIG_PATH=/etc/balena-sound/asound.conf

SOUND_SUPERVISOR_PORT="${SOUND_SUPERVISOR_PORT:-80}"
SOUND_SUPERVISOR="127.0.0.1:${SOUND_SUPERVISOR_PORT}"
export SOUND_SUPERVISOR

# Exit cleanly (systemd won't restart: units use Restart=on-failure) when a plugin is disabled
exit_if_disabled() {
  local var="SOUND_DISABLE_$1"
  if [[ -n "${!var:-}" ]]; then
    echo "$1 is disabled, exiting..."
    exit 0
  fi
}

wait_for_supervisor() {
  until curl --silent --output /dev/null "http://$SOUND_SUPERVISOR/ping"; do
    echo "Waiting for sound supervisor at $SOUND_SUPERVISOR"
    sleep 3
  done
}

# Current mode from the supervisor (runtime changes via API), falling back to the env file
current_mode() {
  local mode
  mode="$(curl --silent --max-time 3 "http://$SOUND_SUPERVISOR/mode" || true)"
  echo "${mode:-${SOUND_MODE:-MULTI_ROOM}}"
}

wait_for_pulse() {
  local tries=${1:-60}
  until pactl info >/dev/null 2>&1; do
    tries=$((tries - 1))
    if [[ $tries -le 0 ]]; then
      echo "WARNING: PulseAudio not reachable at $PULSE_SERVER, continuing anyway..."
      return 0
    fi
    sleep 1
  done
}
