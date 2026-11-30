#!/bin/bash
# Native port of plugins/airplay/start.sh
set -e
# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"
exit_if_disabled AIRPLAY

wait_for_pulse 60

CONF=/run/balena-sound/shairport-sync.conf
mkdir -p "$(dirname "$CONF")"
cat > "$CONF" << EOF
general = {
    name = "$SOUND_DEVICE_NAME";
    interpolation = "soxr";
    output_backend = "alsa";
    mdns_backend = "avahi";
    port = 5000;
    udp_port_base = 6001;
    udp_port_range = 10;
    drift_tolerance_in_seconds = 0.002;
    resync_threshold_in_seconds = 0.050;
    default_airplay_volume = 0.0;
    ignore_volume_control = "yes";
};

metadata = {
    enabled = "yes";
    include_cover_art = "yes";
    pipe_name = "/tmp/shairport-sync-metadata";
    pipe_timeout = 5000;
};

sessioncontrol = {
    allow_session_interruption = "yes";
    session_timeout = 120;
};

alsa = {
    output_device = "default";
    mixer_control_name = "PCM";
    mixer_device = "default";
    output_rate = 48000;
    output_format = "S24_3LE";
    disable_synchronization = "no";
    period_size = 1024;
    buffer_size = 8192;
    use_mmap_if_available = "yes";
};

diagnostics = {
    disable_resend_requests = "no";
    log_verbosity = 1;
    log_show_time_since_startup = "yes";
    log_show_time_since_last_message = "yes";
};
EOF

# AirPlay 2 only if nqptp is installed and enabled
if systemctl is-enabled --quiet balena-sound-nqptp.service 2>/dev/null; then
  cat >> "$CONF" << EOF

airplay_2 = {
    enabled = "yes";
    nqptp_shared_memory_interface_name = "nqptp";
};
EOF
fi

echo "Starting shairport-sync as '$SOUND_DEVICE_NAME'"
exec /usr/local/bin/shairport-sync -c "$CONF"
