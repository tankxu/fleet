#!/usr/bin/env bash
# Sign an unsigned Fleet.app from the CI build job.
#
# Usage: scripts/fleet-ci/sign-mac-app.sh <Fleet.app>
#
# With a keychain from import-signing-cert.sh, signs with the first
# "Developer ID Application" identity found, else the first "Apple
# Development" one, inside-out like scripts/sign-cmux-bundle.sh but with
# fleet-mac.entitlements (nothing that needs a provisioning profile).
# Without one, falls back to an ad-hoc signature, which is what
# scripts/install-fleet.sh produces locally.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"
APP="${1:?usage: $0 <Fleet.app>}"
KEYCHAIN="${RUNNER_TEMP:-/tmp}/fleet-signing.keychain-db"

[[ -d "$APP/Contents" ]] || { echo "error: not an app bundle: $APP" >&2; exit 1; }

pick_identity() {
  local kind="$1"
  security find-identity -v -p codesigning "$KEYCHAIN" 2>/dev/null \
    | awk -v kind="$kind" 'index($0, "\"" kind ":") { print $2; exit }'
}

IDENTITY=""
if [[ -f "$KEYCHAIN" ]]; then
  IDENTITY="$(pick_identity "Developer ID Application")"
  KIND="Developer ID Application"
  if [[ -z "$IDENTITY" ]]; then
    IDENTITY="$(pick_identity "Apple Development")"
    KIND="Apple Development"
  fi
fi

if [[ -z "$IDENTITY" ]]; then
  echo "::warning::No signing certificate configured; Fleet.app is ad-hoc signed (same as a local install-fleet.sh build)."
  /usr/bin/codesign --force --deep --sign - "$APP"
  /usr/bin/codesign --verify --deep --strict "$APP"
  exit 0
fi

echo "==> Signing with the $KIND identity"
if [[ "$KIND" == "Developer ID Application" ]]; then
  TS=(--timestamp)
else
  TS=(--timestamp=none)
fi
COMMON=(--force --options runtime "${TS[@]}" --keychain "$KEYCHAIN" --sign "$IDENTITY")

# 1. CLI helpers (fleet CLI, ghostty helper, diff sidecar, ...).
for helper in "$APP/Contents/Resources/bin"/*; do
  [[ -f "$helper" && -x "$helper" ]] || continue
  echo "    helper  $(basename "$helper")"
  /usr/bin/codesign "${COMMON[@]}" --entitlements "$REPO_ROOT/cmux-helper.entitlements" "$helper"
done

# 2. Plugins (dock tile).
if [[ -d "$APP/Contents/PlugIns" ]]; then
  while IFS= read -r -d '' plugin; do
    echo "    plugin  $(basename "$plugin")"
    /usr/bin/codesign "${COMMON[@]}" --deep "$plugin"
  done < <(find "$APP/Contents/PlugIns" -mindepth 1 -maxdepth 1 -print0)
fi

# 3. Frameworks (Sparkle and friends). Fleet is not sandboxed, so Sparkle's
#    sandbox-only XPC services go, as in the upstream release signing.
if [[ -d "$APP/Contents/Frameworks" ]]; then
  "$REPO_ROOT/scripts/remove-sparkle-sandbox-xpc-services.sh" "$APP"
  while IFS= read -r -d '' framework; do
    echo "    framework $(basename "$framework")"
    /usr/bin/codesign "${COMMON[@]}" --deep "$framework"
  done < <(find "$APP/Contents/Frameworks" -mindepth 1 -maxdepth 1 -print0)
fi

# 4. The app itself, without --deep so the nested signatures stay as made.
echo "    app     $(basename "$APP")"
/usr/bin/codesign "${COMMON[@]}" --entitlements "$HERE/fleet-mac.entitlements" "$APP"

/usr/bin/codesign --verify --deep --strict --verbose=2 "$APP"
/usr/bin/codesign -dv "$APP" 2>&1 | grep -E '^(Identifier|TeamIdentifier)='
