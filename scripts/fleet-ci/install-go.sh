#!/usr/bin/env bash
# Install the Go toolchain that scripts/build-libtailscale-ios.sh pins, from
# go.dev, checked against a pinned sha256, and put it on PATH for later steps.
#
# Usage: scripts/fleet-ci/install-go.sh
set -euo pipefail

GO_VERSION="go1.27.4"
GO_ARCHIVE="$GO_VERSION.darwin-arm64.tar.gz"
# From https://go.dev/dl/?mode=json&include=all
GO_SHA256="91a44a2b8a716600ad94a4f143e156116620db8828086a6e3602291be9bd0bb4"

DEST="${RUNNER_TOOL_CACHE:-${RUNNER_TEMP:-/tmp}}/fleet-go/$GO_VERSION"
if [[ ! -x "$DEST/go/bin/go" ]]; then
  WORK="$(mktemp -d "${RUNNER_TEMP:-/tmp}/fleet-go.XXXXXX")"
  trap 'rm -rf "$WORK"' EXIT
  curl -fsSL --retry 3 -o "$WORK/$GO_ARCHIVE" "https://go.dev/dl/$GO_ARCHIVE"
  echo "$GO_SHA256  $WORK/$GO_ARCHIVE" | shasum -a 256 -c -
  mkdir -p "$DEST"
  tar -C "$DEST" -xzf "$WORK/$GO_ARCHIVE"
fi

"$DEST/go/bin/go" version
if [[ -n "${GITHUB_PATH:-}" ]]; then
  echo "$DEST/go/bin" >> "$GITHUB_PATH"
fi
