#!/bin/bash
# Native port of core/multiroom/client/start.sh
set -e
# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"

wait_for_supervisor
MODE="$(current_mode)"
SNAPSERVER="$(curl --silent --max-time 3 "http://$SOUND_SUPERVISOR/multiroom/master" || true)"
SNAPSERVER="${SNAPSERVER:-127.0.0.1}"

if [[ "$MODE" != "MULTI_ROOM" && "$MODE" != "MULTI_ROOM_CLIENT" ]]; then
  echo "Multi-room client disabled in mode $MODE. Exiting..."
  exit 0
fi

ARGS=(--host "$SNAPSERVER" --logfilter '*:error' --player pulse)
[[ -n "${SOUND_MULTIROOM_LATENCY:-}" ]] && ARGS+=(--latency "$SOUND_MULTIROOM_LATENCY")

# Snapcast client id: device name with invalid host name characters replaced by dashes
if [[ -n "${SOUND_DEVICE_NAME_SET:-}" ]]; then
  ARGS+=(--hostID "$(sed -e 's/[^A-Za-z0-9.-]/-/g' <<<"$SOUND_DEVICE_NAME")")
else
  ARGS+=(--hostID "$BALENA_DEVICE_UUID")
fi

wait_for_pulse 60
export PULSE_SINK=balena-sound.output
echo "Starting multi-room client ($MODE), server: $SNAPSERVER"
exec /usr/bin/snapclient "${ARGS[@]}"
