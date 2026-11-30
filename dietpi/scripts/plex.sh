#!/bin/bash
# Native port of plugins/plex/start.sh (plex-mpv-shim; no login needed, uses GDM discovery)
set -e
# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"
exit_if_disabled PLEX

CONFIG_DIR=/var/lib/balena-sound/plex/config
export XDG_CONFIG_HOME=$CONFIG_DIR XDG_CACHE_HOME=/var/lib/balena-sound/plex/cache
mkdir -p "$CONFIG_DIR/plex-mpv-shim" "$XDG_CACHE_HOME"

cat > "$CONFIG_DIR/plex-mpv-shim/mpv.conf" << 'EOF'
ao=pulse
vo=null
EOF

cat > "$CONFIG_DIR/plex-mpv-shim/conf.json" << EOF
{
    "player_name": "$SOUND_DEVICE_NAME",
    "http_port": "32433",
    "enable_gui": false,
    "fullscreen": false
}
EOF

wait_for_pulse 60
echo "Starting Plex plugin as '$SOUND_DEVICE_NAME'"
exec /opt/plex-venv/bin/plex-mpv-shim
