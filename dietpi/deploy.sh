#!/bin/bash
# Copies a release (the directory this script lives in) onto the system. No apt, no builds.
# Used by install.sh (first install) and update.sh (updates). Idempotent.
set -euo pipefail

SRC="$(cd "$(dirname "$0")" && pwd)"
ROOT=/opt/balena-sound
ETC=/etc/balena-sound

install -d "$ROOT" "$ETC" /var/lib/balena-sound /var/lib/snapserver /run/balena-sound
rm -rf "$ROOT/scripts" "$ROOT/supervisor" "$ROOT/systemd"
cp -a "$SRC/scripts" "$SRC/supervisor" "$SRC/systemd" "$ROOT/"
cp -a "$SRC/install.sh" "$SRC/update.sh" "$SRC/deploy.sh" "$SRC/VERSION" "$ROOT/"
chmod +x "$ROOT"/scripts/*.sh "$ROOT"/*.sh

# Fleet-wide env: keep the existing file (it holds secrets); ship defaults as .dist
cp "$SRC/config/balena-sound.env" "$ETC/balena-sound.env.dist"
[[ -f "$ETC/balena-sound.env" ]] || cp "$SRC/config/balena-sound.env" "$ETC/balena-sound.env"
[[ -f "$ETC/local.env" ]] || cp "$SRC/config/local.env.example" "$ETC/local.env"
chmod 600 "$ETC/balena-sound.env" "$ETC/local.env"
cp "$SRC/config/update.conf.example" "$ETC/"
cp "$SRC/config/system.pa" "$SRC/config/asound.conf" "$SRC/config/snapserver.conf" "$ETC/"

for f in "$SRC"/systemd/*; do install -m 644 "$f" /etc/systemd/system/; done
systemctl daemon-reload
