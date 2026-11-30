#!/bin/bash
# Native port of core/audio/start.sh: builds the balenaSound sink graph on the running
# PulseAudio daemon (see docs/ARCHITECTURE.md). Run as a oneshot after PulseAudio starts.
set -u
# shellcheck source=common.sh
source "$(dirname "$0")/common.sh"

SOUND_INPUT_LATENCY="${SOUND_INPUT_LATENCY:-200}"
SOUND_OUTPUT_LATENCY="${SOUND_OUTPUT_LATENCY:-200}"

# Pick the hardware sink for "balena-sound.output".
# AUDIO_OUTPUT (substring of the sink name) wins; otherwise USB > DAC/other > headphones > HDMI.
select_output_sink() {
  local sinks
  sinks="$(pactl list short sinks | awk '{print $2}' | grep -vE '^(balena-sound\.|snapcast$)')"
  [[ -z "$sinks" ]] && return 0

  if [[ -n "${AUDIO_OUTPUT:-}" ]]; then
    local match
    match="$(grep -i -- "$AUDIO_OUTPUT" <<<"$sinks" | head -n1)"
    if [[ -n "$match" ]]; then echo "$match"; return 0; fi
    echo "AUDIO_OUTPUT='$AUDIO_OUTPUT' matched no sink, using automatic selection." >&2
  fi

  local pattern match
  for pattern in 'usb' '^(?!.*(usb|headphones|hdmi))' 'headphones' 'hdmi'; do
    match="$(grep -iP -- "$pattern" <<<"$sinks" | head -n1)"
    if [[ -n "$match" ]]; then echo "$match"; return 0; fi
  done
  head -n1 <<<"$sinks"
}

# Wait up to ~15s for hardware sinks (udev may be slow on the Pi)
wait_for_hardware_sink() {
  for _ in $(seq 1 15); do
    if pactl list short sinks | awk '{print $2}' | grep -qvE '^(balena-sound\.|snapcast$)'; then
      return 0
    fi
    sleep 1
  done
  return 1
}

wait_for_pulse 60

# Supervisor decides the mode; fall back to the env file if it is slow to come up
MODE="${SOUND_MODE:-MULTI_ROOM}"
for _ in $(seq 1 20); do
  if curl --silent --output /dev/null "http://$SOUND_SUPERVISOR/ping"; then
    MODE="$(current_mode)"
    break
  fi
  sleep 2
done
echo "Audio routing for mode: $MODE"

# Idempotent: drop anything from a previous run
pactl unload-module module-loopback >/dev/null 2>&1 || true
for sink in balena-sound.input balena-sound.output snapcast; do
  pactl list short modules | awk -v s="sink_name=$sink" '$2=="module-null-sink" && index($0,s) {print $1}' |
    while read -r idx; do pactl unload-module "$idx" >/dev/null 2>&1 || true; done
done

pactl load-module module-null-sink sink_name=balena-sound.input >/dev/null
pactl load-module module-null-sink sink_name=balena-sound.output >/dev/null
pactl load-module module-null-sink sink_name=snapcast >/dev/null
pactl set-default-sink balena-sound.input

case "$MODE" in
  STANDALONE | MULTI_ROOM_CLIENT) INPUT_TARGET=balena-sound.output ;;
  *) INPUT_TARGET=snapcast ;;
esac
echo "Routing 'balena-sound.input' to '$INPUT_TARGET'."
pactl load-module module-loopback latency_msec="$SOUND_INPUT_LATENCY" \
  source=balena-sound.input.monitor sink="$INPUT_TARGET" >/dev/null

if wait_for_hardware_sink; then
  OUTPUT="$(select_output_sink)"
  echo "Routing 'balena-sound.output' to '$OUTPUT'."
  pactl load-module module-loopback latency_msec="$SOUND_OUTPUT_LATENCY" \
    source=balena-sound.output.monitor sink="$OUTPUT" >/dev/null
else
  echo "WARNING: no audio hardware sink found; output will be silent until one appears and this service is restarted." >&2
fi

if [[ -n "${SOUND_ENABLE_SOUNDCARD_INPUT:-}" ]]; then
  SOURCE="$(pactl list short sources | awk '{print $2}' | grep -v '\.monitor$' | head -n1)"
  if [[ -n "$SOURCE" ]]; then
    echo "Routing audio from '$SOURCE' into 'balena-sound.input'"
    pactl load-module module-loopback source="$SOURCE" sink=balena-sound.input >/dev/null
  fi
fi
