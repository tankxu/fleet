#!/usr/bin/env bash
# Builds TailscaleC.xcframework (libtailscale as a static library for iOS
# devices and the arm64 Simulator) for Packages/iOS/CmuxMobileTailnet.
#
# The source is pinned to one libtailscale commit. Go modules are downloaded
# and checked against sum.golang.org online; the build itself runs offline
# (safe-build locally, scripts/fleet-ci/offline.sh in CI), so no third-party
# code runs with network access.
#
# Usage: scripts/build-libtailscale-ios.sh [--force]
set -euo pipefail

LIBTAILSCALE_REPO="https://github.com/tailscale/libtailscale.git"
# 2026-12-03 "go.mod: bump tailscale.com to 1.106.3"
LIBTAILSCALE_COMMIT="da5e102"
GO_TOOLCHAIN="go1.27.4"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUTPUT="$ROOT/Packages/iOS/CmuxMobileTailnet/Frameworks/TailscaleC.xcframework"
CACHE="${FLEET_LIBTAILSCALE_CACHE:-$HOME/Library/Caches/fleet-libtailscale}"
SOURCE="$CACHE/libtailscale-$LIBTAILSCALE_COMMIT"
BUILD="$CACHE/build-$LIBTAILSCALE_COMMIT"

# Fleet's patch: UDP connections cross into Swift as SOCK_DGRAM socket pairs,
# so each datagram stays whole (remote desktop video). A build stamped with an
# older patch is rebuilt.
PATCH="$ROOT/scripts/libtailscale-udp-dgram.patch"
STAMP_FILE="$(dirname "$OUTPUT")/.TailscaleC.fleet-build"
STAMP="$LIBTAILSCALE_COMMIT+$(shasum -a 256 "$PATCH" | cut -c1-16)"

if [[ -d "$OUTPUT" && "${1:-}" != "--force" && "$(cat "$STAMP_FILE" 2>/dev/null)" == "$STAMP" ]]; then
  echo "TailscaleC.xcframework already built ($OUTPUT); pass --force to rebuild"
  exit 0
fi

if command -v safe-build >/dev/null; then
  OFFLINE=(safe-build --)
elif [[ -n "${CI:-}" ]]; then
  OFFLINE=("$ROOT/scripts/fleet-ci/offline.sh")
else
  echo "safe-build is required (see /Users/Shared/LocalDev/CLAUDE.md)" >&2
  exit 1
fi

if [[ ! -d "$SOURCE/.git" ]]; then
  mkdir -p "$CACHE"
  git clone --quiet "$LIBTAILSCALE_REPO" "$SOURCE"
fi
git -C "$SOURCE" checkout --quiet --force "$LIBTAILSCALE_COMMIT"
git -C "$SOURCE" clean --quiet -fd
git -C "$SOURCE" apply "$PATCH"

# Online: download modules only (nothing is compiled or run), then verify them.
(cd "$SOURCE" && GOTOOLCHAIN="$GO_TOOLCHAIN" go mod download && GOTOOLCHAIN="$GO_TOOLCHAIN" go mod verify)

build_slice() {
  local name="$1" wrapper="$2"
  mkdir -p "$BUILD/$name"
  (cd "$SOURCE" && "${OFFLINE[@]}" env GOPROXY=off GOFLAGS=-mod=readonly GOTOOLCHAIN="$GO_TOOLCHAIN" \
    CGO_ENABLED=1 GOOS=ios GOARCH=arm64 CC="$SOURCE/swift/script/$wrapper" \
    go build -trimpath -ldflags=-w -tags ios -buildmode=c-archive -o "$BUILD/$name/libtailscale.a" .)
}
build_slice ios-arm64 clangwrap-ios.sh
build_slice ios-sim-arm64 clangwrap-ios-sim-arm.sh

HEADERS="$BUILD/headers"
rm -rf "$HEADERS"
# A subfolder, so the module map does not collide with other xcframeworks'
# module maps when Xcode copies headers into the shared include/ folder.
mkdir -p "$HEADERS/TailscaleC"
cp "$SOURCE/tailscale.h" "$HEADERS/TailscaleC/"
cat > "$HEADERS/TailscaleC/module.modulemap" <<'EOF'
module TailscaleC {
    header "tailscale.h"
    export *
}
EOF

rm -rf "$OUTPUT"
xcodebuild -create-xcframework \
  -library "$BUILD/ios-arm64/libtailscale.a" -headers "$HEADERS" \
  -library "$BUILD/ios-sim-arm64/libtailscale.a" -headers "$HEADERS" \
  -output "$OUTPUT" >/dev/null
echo "$STAMP" > "$STAMP_FILE"
echo "Built $OUTPUT (libtailscale $LIBTAILSCALE_COMMIT, Fleet UDP patch)"
