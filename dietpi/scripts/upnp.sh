#!/bin/bash
# Native port of plugins/upnp/start.sh
# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"
exit_if_disabled UPNP
wait_for_pulse 60

echo "Starting UPnP plugin as '$SOUND_DEVICE_NAME'"
exec /usr/bin/gmediarender \
  --friendly-name "$SOUND_DEVICE_NAME" \
  -u "$BALENA_DEVICE_UUID" \
  --port=49494
