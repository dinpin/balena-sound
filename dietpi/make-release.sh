#!/bin/bash
# Build the architecture-independent DietPi release tarball (the supervisor is pure JS,
# compiled here so the Pi never runs tsc/npm install).
#   ./dietpi/make-release.sh [version]     -> dist/balena-sound-dietpi-<version>.tar.gz (+ .sha256)
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${1:-$(git -C "$REPO" describe --tags --always --dirty 2>/dev/null || date +%Y%m%d%H%M)}"
OUT="$REPO/dist"
STAGE="$(mktemp -d)/balena-sound-dietpi"

mkdir -p "$OUT" "$STAGE/supervisor"

echo "==> Building supervisor"
(cd "$REPO/core/sound-supervisor" && npm ci --no-audit --no-fund --ignore-scripts && npm run build)

echo "==> Installing production dependencies"
cp -a "$REPO/core/sound-supervisor/build" "$STAGE/supervisor/build"
cp "$REPO/core/sound-supervisor/package.json" "$REPO/core/sound-supervisor/package-lock.json" "$STAGE/supervisor/"
(cd "$STAGE/supervisor" && npm ci --omit=dev --omit=optional --no-audit --no-fund --ignore-scripts)
# balena-sdk is only used on balenaOS (loaded lazily); drop it from the native image
rm -rf "$STAGE/supervisor/node_modules/balena-sdk"

echo "==> Assembling"
cp -a "$REPO/dietpi/scripts" "$REPO/dietpi/systemd" "$REPO/dietpi/config" "$STAGE/"
cp "$REPO/dietpi/install.sh" "$REPO/dietpi/update.sh" "$REPO/dietpi/deploy.sh" "$STAGE/"
echo "$VERSION" > "$STAGE/VERSION"
chmod +x "$STAGE"/*.sh "$STAGE"/scripts/*.sh

TARBALL="$OUT/balena-sound-dietpi-$VERSION.tar.gz"
tar -C "$(dirname "$STAGE")" -czf "$TARBALL" balena-sound-dietpi
(cd "$OUT" && shasum -a 256 "$(basename "$TARBALL")" > "$(basename "$TARBALL").sha256")
echo "==> $TARBALL"
cat "$TARBALL.sha256"
