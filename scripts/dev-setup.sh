#!/usr/bin/env bash
# Turnkey dev-build entrypoint: build + launch the macOS dev app, and
# (optionally) the iOS dev build auto-paired to it over LAN/Tailscale, with no QR
# scan. Fleet has no accounts, so there is nothing to sign in to.
#
# Everything here is DEBUG-only and targets the TAGGED app/socket/bundle id, so
# it never touches the user's stable cmux instance.
#
# Flow (--surface both):
#   1. Enable the iOS pairing host on the tagged build (opt-in, default OFF):
#        defaults write com.cmuxterm.app.debug.<tag-id> mobile.iOSPairingHost.enabled -bool true
#      Written BEFORE the macOS launch so a single build binds the NWListener on
#      first launch. NOTE: the first bind per bundle id triggers a one-time macOS
#      "Local Network" permission prompt; click Allow.
#   2. Build + launch the macOS dev app via reload.sh --tag <t> --launch.
#   3. Build the iOS dev app, then let mobile-dev-launch.sh mint a target-specific
#      pairing ticket and launch the app. Simulator and device policies stay
#      distinct.
#
# Usage:
#   scripts/dev-setup.sh --tag grid                 # macOS + iOS, auto-pair
#   scripts/dev-setup.sh --tag grid --surface mac   # macOS only
#   scripts/dev-setup.sh --tag grid --surface ios   # iOS only (needs Mac listener up)
#   scripts/dev-setup.sh --tag grid --no-pair       # build both, skip auto-pair
#
# Flags:
#   --tag <t>           required; tags the macOS + iOS dev builds.
#   --surface <s>       mac | ios | both   (default both)
#   --profile <name>    apply an environment preset after the app is up. Replays
#                       scripts/dev-profiles/<name>.json against the tagged debug
#                       socket (composer, notif, browser, groups, multi-mac, ...).
#                       Accepts a comma-list to compose (e.g. composer,browser).
#                       Run `scripts/dev-profiles/replay-cli.mjs --list` for names.
#   --no-pair           skip enabling the host + minting + auto-pair.
#   --simulator <name>  iOS simulator name (default "iPhone 17").
#   --device            target a connected iPhone instead of the simulator.

set -euo pipefail

TAG=""
SURFACE="both"            # mac | ios | both
PROFILE=""
NO_PAIR=0
SIMULATOR_NAME="iPhone 17"
IOS_TARGET="simulator"   # simulator | device

usage() { sed -n '2,40p' "$0"; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --tag) TAG="${2:-}"; shift 2 ;;
    --surface) SURFACE="${2:-}"; shift 2 ;;
    --profile) PROFILE="${2:-}"; shift 2 ;;
    --no-pair) NO_PAIR=1; shift ;;
    --simulator) SIMULATOR_NAME="${2:-}"; shift 2 ;;
    --device) IOS_TARGET="device"; shift ;;
    --agent)
      echo "error: --agent was removed: Fleet has no accounts" >&2
      exit 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "error: unknown arg $1" >&2; usage >&2; exit 2 ;;
  esac
done

[[ -n "$TAG" ]] || { echo "error: --tag is required" >&2; usage >&2; exit 2; }
case "$SURFACE" in
  mac|ios|both) ;;
  *) echo "error: --surface must be mac|ios|both (got '$SURFACE')" >&2; exit 2 ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
PROFILE_REPLAY="$SCRIPT_DIR/dev-profiles/replay-cli.mjs"
# shellcheck source=scripts/lib/mobile-attach.sh
source "$SCRIPT_DIR/lib/mobile-attach.sh"

# Validate before enabling the host or starting either build. The shared validator also rejects the stable instance sentinel.
if ! cmux_attach_validate_dev_tag "$TAG"; then
  exit 2
fi

# --- profiles: validate up front (P3) ---------------------------------------
# Fail fast on an unknown profile name BEFORE any heavy build/launch work, so a
# typo doesn't cost a full build. --dry-run validates parse + resolution without
# touching a socket; it lists the available profiles on an unknown name.
if [[ -n "$PROFILE" ]]; then
  if ! node "$PROFILE_REPLAY" --dry-run --profile "$PROFILE" >/dev/null; then
    echo "error: invalid --profile '$PROFILE'." >&2
    echo "available profiles:" >&2
    node "$PROFILE_REPLAY" --list | sed 's/^/  /' >&2
    exit 2
  fi
fi

# --- tag identity (delegated to scripts/lib/mobile-attach.sh) ----------------
# slug -> socket path + DerivedData; tag-id -> bundle id. The shared lib owns the
# exact derivation so it stays in sync with reload.sh / cmux-debug-cli.sh.
dev_setup__sanitize_path() { cmux_attach__slug "$1"; }
dev_setup__sanitize_bundle() {
  local cleaned
  cleaned="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/./g; s/^\.+//; s/\.+$//; s/\.+/./g')"
  [[ -n "$cleaned" ]] || cleaned="agent"
  printf '%s' "$cleaned"
}

TAG_SLUG="$(dev_setup__sanitize_path "$TAG")"
TAG_ID="$(dev_setup__sanitize_bundle "$TAG")"
BUNDLE_ID="com.cmuxterm.app.debug.${TAG_ID}"
SOCKET_PATH="/tmp/cmux-debug-${TAG_SLUG}.sock"

# --- enable the iOS pairing host (must precede the macOS launch) -------------
enable_pairing_host() {
  echo "==> enabling iOS pairing host on $BUNDLE_ID (opt-in, default OFF)"
  echo "    (first bind per bundle id triggers a one-time macOS Local Network prompt; click Allow)"
  # The host listener is opt-in. createAttachTicket returns empty routes unless
  # the NWListener is bound. MobileHostService.start() reads this default at app
  # launch (applicationDidFinishLaunching), so it must be written BEFORE the
  # macOS launch below. The tagged bundle id is targeted, never the stable app.
  cmux_attach_enable_pairing_host "$TAG"
}

# --- macOS build + launch -----------------------------------------------------
# Writing the pairing default first means a single reload.sh build binds the
# listener on its first launch (no double build).
build_and_launch_mac() {
  echo "==> building + launching macOS dev app (tag: $TAG)"
  # reload.sh --launch builds the tagged Debug app and opens it.
  "$REPO_ROOT/scripts/reload.sh" --tag "$TAG" --launch
}

# --- iOS build + target-aware launch ----------------------------------------
build_and_launch_ios() {
  local auto_pair="${1:-0}"
  echo "==> building iOS dev app (tag: $TAG)"
  # --no-launch: build + install only. mobile-dev-launch.sh below does the launch
  # with the auto-pair env, so a plain reload launch would be redundant (and would
  # launch unpaired).
  local ios_args=(--tag "$TAG" --no-launch)
  if [[ "$IOS_TARGET" == "device" ]]; then
    # --device-only skips the simulator build/boot entirely (--device would also
    # reload the default simulator first and can fail before reaching the iPhone).
    ios_args+=(--device-only)
  else
    # Build + install onto the SAME simulator mobile-dev-launch.sh launches on,
    # so the requested sim has the freshly built app (reload defaults to iPhone 17).
    ios_args+=(--simulator "$SIMULATOR_NAME")
  fi
  "$REPO_ROOT/ios/scripts/reload.sh" "${ios_args[@]}"

  echo "==> launching iOS dev app$([[ "$auto_pair" -eq 1 ]] && printf ' (auto-pairing)')"
  local launch_args=(--tag "$TAG")
  if [[ "$auto_pair" -eq 1 ]]; then
    launch_args+=(--attach)
  fi
  if [[ "$IOS_TARGET" == "device" ]]; then
    launch_args+=(--device)
  else
    launch_args+=(--simulator "$SIMULATOR_NAME")
  fi
  "$REPO_ROOT/scripts/mobile-dev-launch.sh" "${launch_args[@]}"
}

# --- apply environment profile(s) (P3) --------------------------------------
# Profiles provision a realistic test environment against the TAGGED Mac socket
# via scripts/cmux-debug-cli.sh. The replay engine spawns the debug CLI, which
# refuses without CMUX_TAG and never touches the stable app.
#
# This must run BEFORE build_and_launch_ios: the simulator launch path
# (mobile-dev-launch.sh -> `simctl launch --console-pty`) attaches to the app
# console and blocks until the app exits, so anything after it would never run.
# Profiles only need the Mac socket anyway, and seeding before the phone attaches
# means the phone sees the seeded workspaces/groups immediately. For --surface
# ios the tagged Mac app must already be running.
apply_profile() {
  echo "==> applying profile(s) '$PROFILE' against $SOCKET_PATH"
  # The Mac app needs its socket bound before the debug CLI can connect. Poll
  # the socket file (the real readiness signal), bounded so a never-launching
  # app fails clearly instead of hanging.
  local _attempt
  for _attempt in $(seq 1 40); do
    [[ -S "$SOCKET_PATH" ]] && break
    sleep 0.25
  done
  if [[ ! -S "$SOCKET_PATH" ]]; then
    echo "error: tagged socket $SOCKET_PATH never appeared; is the Mac dev app for tag '$TAG' running?" >&2
    exit 1
  fi
  node "$PROFILE_REPLAY" --tag "$TAG" --profile "$PROFILE" --cwd "$REPO_ROOT"
}

# --- orchestrate ------------------------------------------------------------
AUTO_PAIR=0

# Enable the pairing host BEFORE the macOS launch so a single build binds the
# listener on first launch (the default is read in applicationDidFinishLaunching).
if [[ "$NO_PAIR" -eq 0 && ( "$SURFACE" == "mac" || "$SURFACE" == "both" ) ]]; then
  enable_pairing_host
fi

if [[ "$SURFACE" == "mac" || "$SURFACE" == "both" ]]; then
  build_and_launch_mac
fi

if [[ "$NO_PAIR" -eq 0 && ( "$SURFACE" == "ios" || "$SURFACE" == "both" ) ]]; then
  AUTO_PAIR=1
fi

# Apply environment profile(s) BEFORE the (blocking) iOS launch. Profiles target
# the Mac socket, so they only need the Mac app up; seeding here means the phone
# sees the seeded state the moment it attaches.
if [[ -n "$PROFILE" ]]; then
  apply_profile
fi

if [[ "$SURFACE" == "ios" || "$SURFACE" == "both" ]]; then
  build_and_launch_ios "$AUTO_PAIR"
fi

echo "==> dev-setup complete (tag: $TAG, surface: $SURFACE)"
