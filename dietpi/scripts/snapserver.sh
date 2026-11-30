#!/bin/bash
# Native port of core/multiroom/server/start.sh. The 6h restart loop is handled by
# RuntimeMaxSec in the systemd unit, so this just runs snapserver in the foreground.
set -e
# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"

wait_for_supervisor
MODE="$(current_mode)"

if [[ "$MODE" != "MULTI_ROOM" ]]; then
  echo "Multi-room server not needed in mode $MODE. Exiting..."
  exit 0
fi

wait_for_pulse 60
# snapserver reads the "snapcast" sink monitor through ALSA's pulse plugin
export PULSE_SOURCE=snapcast.monitor
echo "Starting multi-room server..."
exec /usr/bin/snapserver --config /etc/balena-sound/snapserver.conf
