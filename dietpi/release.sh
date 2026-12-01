#!/bin/bash
# One command: build the DietPi release, tag it and publish it as a GitHub release.
# Pis with UPDATE_AUTO=1 pick it up within ~6h; or push it now with fleet.sh.
#   ./dietpi/release.sh 1.0.1
set -euo pipefail

VERSION="${1:?Usage: release.sh <version, e.g. 1.0.1>}"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
TAG="dietpi-v$VERSION"
command -v gh >/dev/null || { echo "Install the GitHub CLI: brew install gh && gh auth login" >&2; exit 1; }
[[ -z "$(git -C "$REPO" status --porcelain)" ]] || { echo "Commit your changes first." >&2; exit 1; }
git -C "$REPO" push origin HEAD

"$REPO/dietpi/make-release.sh" "$VERSION"
gh release create "$TAG" --repo "$(git -C "$REPO" remote get-url origin)" --target "$(git -C "$REPO" rev-parse HEAD)" \
  --title "DietPi $VERSION" --notes "Native DietPi release $VERSION" \
  "$REPO/dist/balena-sound-dietpi-$VERSION.tar.gz" "$REPO/dist/balena-sound-dietpi-$VERSION.tar.gz.sha256"
echo "Published $TAG"
