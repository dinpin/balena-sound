#!/bin/bash
# balenaSound native installer for DietPi / Debian (bookworm, trixie; armhf, arm64, amd64).
# Run as root on the device, from an extracted release tarball (see dietpi/make-release.sh):
#   sudo ./install.sh                      # everything
#   sudo ./install.sh --skip-airplay2      # AirPlay 1 from apt instead of building AirPlay 2
#   sudo ./install.sh --skip plex,upnp     # leave plugins out (comma separated)
#   sudo ./install.sh --uninstall
# Idempotent: safe to re-run.
set -euo pipefail

SNAPCAST_VERSION="${SNAPCAST_VERSION:-0.35.0}"
SHAIRPORT_VERSION="${SHAIRPORT_VERSION:-5.6.3}"
NQPTP_VERSION="${NQPTP_VERSION:-1.2.9}"

SRC="$(cd "$(dirname "$0")" && pwd)"
ROOT=/opt/balena-sound
ETC=/etc/balena-sound
SKIP=","
AIRPLAY2=1
UNINSTALL=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --skip) SKIP=",$2,"; shift 2 ;;
    --skip-airplay2) AIRPLAY2=0; shift ;;
    --uninstall) UNINSTALL=1; shift ;;
    -h|--help) sed -n 2,9p "$0"; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

log() { echo -e "\n==> $*"; }
skipped() { [[ "$SKIP" == *",$1,"* ]]; }
[[ $EUID -eq 0 ]] || { echo "Run as root." >&2; exit 1; }

UNITS=(pulseaudio supervisor audio-route multiroom-server multiroom-client spotify nqptp airplay bluetooth upnp plex)

if [[ $UNINSTALL -eq 1 ]]; then
  log "Uninstalling balenaSound (packages and /var/lib/balena-sound are kept)"
  systemctl disable --now balena-sound.target 2>/dev/null || true
  for u in "${UNITS[@]}"; do systemctl disable --now "balena-sound-$u.service" 2>/dev/null || true; done
  rm -f /etc/systemd/system/balena-sound*.service /etc/systemd/system/balena-sound*.target \
        /etc/systemd/system/balena-sound*.timer
  rm -rf "$ROOT" "$ETC" /etc/pulse/client.conf.d/balena-sound.conf
  systemctl daemon-reload
  exit 0
fi

ARCH="$(dpkg --print-architecture)"
CODENAME="$(. /etc/os-release && echo "${VERSION_CODENAME:-trixie}")"
log "Installing for $ARCH / $CODENAME"

# ---------------------------------------------------------------- base packages
log "Installing apt packages"
export DEBIAN_FRONTEND=noninteractive
apt-get update
PKGS=(curl ca-certificates jq rfkill alsa-utils libasound2-plugins avahi-daemon avahi-utils dbus
      pulseaudio pulseaudio-utils nodejs)
skipped bluetooth || PKGS+=(bluez bluez-tools pulseaudio-module-bluetooth)
skipped upnp || PKGS+=(gmediarender gstreamer1.0-plugins-base gstreamer1.0-plugins-good
                       gstreamer1.0-plugins-ugly gstreamer1.0-pulseaudio)
skipped plex || PKGS+=(python3 python3-venv mpv)
if ! skipped airplay && [[ $AIRPLAY2 -eq 0 ]]; then PKGS+=(shairport-sync); fi
apt-get install -y --no-install-recommends "${PKGS[@]}"

# Services we run ourselves must not also be started by their packages
for u in shairport-sync snapserver snapclient gmediarender pulseaudio; do
  systemctl disable --now "$u.service" 2>/dev/null || true
done
systemctl disable --now pulseaudio.socket 2>/dev/null || true
systemctl enable --now avahi-daemon.service
if ! skipped bluetooth; then systemctl enable --now bluetooth.service; fi

# Per-user PulseAudio must never auto-spawn next to our system-wide instance
mkdir -p /etc/pulse/client.conf.d
echo "autospawn = no" > /etc/pulse/client.conf.d/balena-sound.conf
usermod -aG audio pulse 2>/dev/null || true
getent group bluetooth >/dev/null && usermod -aG bluetooth pulse 2>/dev/null || true

# ---------------------------------------------------------------- snapcast (official .deb)
log "Installing snapcast $SNAPCAST_VERSION"
tmp="$(mktemp -d)"
base="https://github.com/snapcast/snapcast/releases/download/v${SNAPCAST_VERSION}"
for pkg in "snapserver_${SNAPCAST_VERSION}-1_${ARCH}_${CODENAME}.deb" \
           "snapclient_${SNAPCAST_VERSION}-1_${ARCH}_${CODENAME}_with-pulse.deb"; do
  curl -fsSL -o "$tmp/$pkg" "$base/$pkg" || { echo "Cannot download $pkg" >&2; exit 1; }
done
apt-get install -y --no-install-recommends "$tmp"/*.deb
rm -rf "$tmp"
systemctl disable --now snapserver.service snapclient.service 2>/dev/null || true

# ---------------------------------------------------------------- AirPlay 2 (shairport-sync + nqptp)
build_airplay2() {
  local tmp swap=""
  tmp="$(mktemp -d)"
  # Building needs RAM: add temporary swap on small boards
  if [[ $(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo) -lt 900 ]]; then
    swap=/var/tmp/bs-build.swap
    if dd if=/dev/zero of="$swap" bs=1M count=512 status=none && chmod 600 "$swap" \
       && mkswap "$swap" >/dev/null && swapon "$swap"; then :; else swap=""; fi
  fi

  apt-get install -y --no-install-recommends build-essential git autoconf automake libtool \
    libpopt-dev libconfig-dev libasound2-dev libavahi-client-dev libssl-dev libsoxr-dev \
    libplist-dev libsodium-dev uuid-dev libgcrypt-dev xxd libplist-utils libavutil-dev \
    libavcodec-dev libavformat-dev pkg-config

  git clone --depth 1 --branch "$NQPTP_VERSION" https://github.com/mikebrady/nqptp.git "$tmp/nqptp"
  (cd "$tmp/nqptp" && autoreconf -fi && ./configure && make -j"$(nproc)" && make install-strip)

  git clone --depth 1 --branch "$SHAIRPORT_VERSION" https://github.com/mikebrady/shairport-sync.git "$tmp/ssync"
  (cd "$tmp/ssync" && autoreconf -fi &&
    ./configure --sysconfdir=/etc --with-alsa --with-soxr --with-avahi --with-ssl=openssl --with-airplay-2 &&
    make -j"$(nproc)" && make install-strip)

  if [[ -n "$swap" ]]; then swapoff "$swap"; rm -f "$swap"; fi
  rm -rf "$tmp"
  systemctl disable --now shairport-sync.service nqptp.service 2>/dev/null || true
}
if ! skipped airplay && [[ $AIRPLAY2 -eq 1 ]]; then
  if [[ -x /usr/local/bin/shairport-sync && -x /usr/local/bin/nqptp ]]; then
    log "AirPlay 2 already built, skipping (delete /usr/local/bin/shairport-sync to rebuild)"
  else
    log "Building AirPlay 2 (shairport-sync $SHAIRPORT_VERSION + nqptp $NQPTP_VERSION) - slow on a Pi Zero 2 W (20-40 min)"
    build_airplay2
  fi
fi
# AirPlay 1 from apt installs to /usr/bin; the unit scripts expect /usr/local/bin
if ! skipped airplay && [[ $AIRPLAY2 -eq 0 ]]; then ln -sf /usr/bin/shairport-sync /usr/local/bin/shairport-sync; fi

# ---------------------------------------------------------------- plex-mpv-shim
if ! skipped plex && [[ ! -x /opt/plex-venv/bin/plex-mpv-shim ]]; then
  log "Installing plex-mpv-shim"

# ---------------------------------------------------------------- deploy release files
# Layout of a release tarball: install.sh update.sh deploy.sh VERSION scripts/ systemd/ config/ supervisor/
log "Deploying files to $ROOT"
"$SRC/deploy.sh"
# Keep this release as the baseline update.sh can roll back to
if [[ "$SRC" != /var/lib/balena-sound/current ]]; then
  rm -rf /var/lib/balena-sound/current /var/lib/balena-sound/previous
  cp -a "$SRC" /var/lib/balena-sound/current
fi

# ---------------------------------------------------------------- enable services
log "Enabling services"
systemctl enable balena-sound.target
ENABLE=(pulseaudio supervisor audio-route multiroom-server multiroom-client spotify)
skipped airplay || ENABLE+=(airplay)
if ! skipped airplay && [[ $AIRPLAY2 -eq 1 ]]; then ENABLE+=(nqptp); fi
skipped bluetooth || ENABLE+=(bluetooth)
skipped upnp || ENABLE+=(upnp)
skipped plex || ENABLE+=(plex)
for u in "${UNITS[@]}"; do systemctl disable "balena-sound-$u.service" 2>/dev/null || true; done
for u in "${ENABLE[@]}"; do systemctl enable "balena-sound-$u.service"; done

if ! grep -q '^SOLOIST_API_KEY=.\+' "$ETC/balena-sound.env"; then
  echo
  echo "!! SOLOIST_API_KEY is not set. Spotify will not start until you add it to $ETC/balena-sound.env"
fi
echo
echo "Edit $ETC/local.env (device name, output card), then start everything with:"
echo "  systemctl start balena-sound.target"
echo "Web UI / API: http://$(hostname).local:\$(grep -oP '^SOUND_SUPERVISOR_PORT=\\K.*' $ETC/balena-sound.env || echo 80)"

  python3 -m venv /opt/plex-venv
  /opt/plex-venv/bin/pip install --no-cache-dir plex-mpv-shim
fi

