#!/usr/bin/env bash
# Run a build command inside scripts/fleet-ci/build.sb (no network, no writes to
# the GitHub file-command directory). CI counterpart of `safe-build --`.
#
# SwiftPM's manifest sandbox and the compiler's macro-plugin sandbox cannot be
# nested inside an outer Seatbelt profile (sandbox_apply: Operation not
# permitted), so `xcodebuild` is shimmed to turn those two inner sandboxes off.
# Explicit-module builds of SDK interfaces (SwiftUI, AppKit) start their macro
# plugins without OTHER_SWIFT_FLAGS, so they are turned off too; the compiler
# then builds those modules in-process, where -disable-sandbox applies.
# The outer profile still blocks the network for everything they run.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROFILE="$HERE/build.sb"

if [[ $# -eq 0 ]]; then
  echo "usage: $0 <command...>" >&2
  exit 2
fi

# GITHUB_ENV, GITHUB_PATH, GITHUB_OUTPUT, GITHUB_STATE and GITHUB_STEP_SUMMARY
# all live in this directory.
if [[ -n "${GITHUB_ENV:-}" ]]; then
  FILE_COMMANDS_DIR="$(dirname "$GITHUB_ENV")"
else
  FILE_COMMANDS_DIR="${RUNNER_TEMP:-/tmp}/_runner_file_commands"
fi
# Seatbelt matches resolved paths (/var is a symlink to /private/var).
mkdir -p "$FILE_COMMANDS_DIR"
FILE_COMMANDS_DIR="$(cd "$FILE_COMMANDS_DIR" && pwd -P)"

SHIM_DIR="$(mktemp -d "${RUNNER_TEMP:-/tmp}/fleet-xcodebuild-shim.XXXXXX")"
cat > "$SHIM_DIR/xcodebuild" <<'SHIM'
#!/bin/bash
# -create-xcframework (Ghostty's zig build) rejects build settings.
for arg in "$@"; do
  [[ "$arg" == -create-xcframework ]] && exec /usr/bin/xcodebuild "$@"
done
exec /usr/bin/xcodebuild -IDEPackageSupportDisableManifestSandbox=YES "$@" 'OTHER_SWIFT_FLAGS=$(inherited) -disable-sandbox' SWIFT_ENABLE_EXPLICIT_MODULES=NO
SHIM
chmod +x "$SHIM_DIR/xcodebuild"

# cargo runs inside Xcode script phases with a scrubbed environment
# (scripts/run-diff-sidecar-cargo.sh), so CARGO_NET_OFFLINE would not reach it;
# the CARGO_HOME config does. Only for this command: later online steps
# (cargo fetch) must not inherit it.
CARGO_CONFIG="${CARGO_HOME:-$HOME/.cargo}/config.toml"
CARGO_CONFIG_BACKUP="$SHIM_DIR/cargo-config.toml"
mkdir -p "$(dirname "$CARGO_CONFIG")"
if [[ -f "$CARGO_CONFIG" ]]; then cp "$CARGO_CONFIG" "$CARGO_CONFIG_BACKUP"; fi
printf '\n[net]\noffline = true\n' >> "$CARGO_CONFIG"
restore() {
  if [[ -f "$CARGO_CONFIG_BACKUP" ]]; then
    cp "$CARGO_CONFIG_BACKUP" "$CARGO_CONFIG"
  else
    rm -f "$CARGO_CONFIG"
  fi
  rm -rf "$SHIM_DIR"
}
trap restore EXIT

echo "==> offline: $*"
PATH="$SHIM_DIR:$PATH" /usr/bin/sandbox-exec \
  -D FILE_COMMANDS_DIR="$FILE_COMMANDS_DIR" \
  -f "$PROFILE" \
  "$@"
