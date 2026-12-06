#!/usr/bin/env bash
# Sign the unsigned iOS build from CI and package it as an .ipa.
#
# Usage: scripts/fleet-ci/sign-ios-app.sh <cmux.app> <profile.mobileprovision> <out.ipa>
#
# Needs a keychain from import-signing-cert.sh holding an "Apple Development"
# identity of the profile's team. The profile may be explicit
# (TEAM.com.tankxu.fleet.ios) or the team wildcard (TEAM.*); Fleet asks for no
# capabilities (ios/Config/fleet.entitlements is empty), so the signed
# entitlements are just the app id, the team id, and the profile's
# get-task-allow — what Xcode itself would sign.
set -euo pipefail

APP="${1:?usage: $0 <app> <profile> <out.ipa>}"
PROFILE="${2:?usage: $0 <app> <profile> <out.ipa>}"
OUT="${3:?usage: $0 <app> <profile> <out.ipa>}"
OUT="$(cd "$(dirname "$OUT")" && pwd)/$(basename "$OUT")"
KEYCHAIN="${RUNNER_TEMP:-/tmp}/fleet-signing.keychain-db"
WORK="$(mktemp -d "${RUNNER_TEMP:-/tmp}/fleet-ios-sign.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$2" 2>/dev/null; }

security cms -D -i "$PROFILE" > "$WORK/profile.plist"
TEAM="$(plist 'TeamIdentifier:0' "$WORK/profile.plist")"
PREFIX="$(plist 'ApplicationIdentifierPrefix:0' "$WORK/profile.plist")"
PROFILE_APP_ID="$(plist 'Entitlements:application-identifier' "$WORK/profile.plist")"
GET_TASK_ALLOW="$(plist 'Entitlements:get-task-allow' "$WORK/profile.plist" || echo false)"
EXPIRES="$(plutil -extract ExpirationDate raw -o - "$WORK/profile.plist")"
DEVICE_COUNT="$(plist 'ProvisionedDevices' "$WORK/profile.plist" | grep -c '^ ' || true)"
BUNDLE_ID="$(plist 'CFBundleIdentifier' "$APP/Info.plist")"
APP_ID="$PREFIX.$BUNDLE_ID"

echo "==> Profile: team $TEAM, app id $PROFILE_APP_ID, $DEVICE_COUNT devices, expires $EXPIRES"
case "$PROFILE_APP_ID" in
  "$APP_ID" | "$PREFIX.*") ;;
  *) echo "error: profile app id $PROFILE_APP_ID does not cover $APP_ID" >&2; exit 1 ;;
esac
if [[ "$(date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$EXPIRES" +%s)" -lt "$(date +%s)" ]]; then
  echo "error: the provisioning profile expired on $EXPIRES" >&2
  exit 1
fi

IDENTITY="$(security find-identity -v -p codesigning "$KEYCHAIN" \
  | awk '/"Apple Development:/ { print $2; exit }')"
if [[ -z "$IDENTITY" ]]; then
  echo "error: no Apple Development identity in the signing keychain" >&2
  exit 1
fi

cat > "$WORK/entitlements.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>application-identifier</key>
	<string>$APP_ID</string>
	<key>com.apple.developer.team-identifier</key>
	<string>$TEAM</string>
	<key>get-task-allow</key>
	<$GET_TASK_ALLOW/>
</dict>
</plist>
PLIST

cp "$PROFILE" "$APP/embedded.mobileprovision"

# A framework whose "executable" is a static archive (iroh-ffi's Iroh.framework)
# is already linked into the app binary and cannot be signed as a dylib; drop
# it unless the app actually loads it (same rule as ios/scripts/upload-testflight.sh).
APP_EXEC="$APP/$(plist CFBundleExecutable "$APP/Info.plist")"
if [[ -d "$APP/Frameworks" ]]; then
  for fw in "$APP/Frameworks"/*.framework; do
    [[ -d "$fw" ]] || continue
    name="$(basename "$fw" .framework)"
    bin="$fw/$name"
    if [[ -f "$bin" ]] && ! file -b "$bin" | grep -q 'dynamically linked shared library'; then
      if otool -L "$APP_EXEC" | grep -q "/$name.framework/"; then
        echo "error: app links $name.framework dynamically but it is not a dylib" >&2
        exit 1
      fi
      echo "    dropping static framework $name.framework"
      rm -rf "$fw"
    fi
  done
fi

COMMON=(--force --timestamp=none --keychain "$KEYCHAIN" --sign "$IDENTITY")
if [[ -d "$APP/Frameworks" ]]; then
  while IFS= read -r -d '' nested; do
    echo "    signing $(basename "$nested")"
    /usr/bin/codesign "${COMMON[@]}" "$nested"
  done < <(find "$APP/Frameworks" -mindepth 1 -maxdepth 1 \( -name '*.framework' -o -name '*.dylib' \) -print0)
fi
if [[ -d "$APP/PlugIns" ]] && [[ -n "$(ls -A "$APP/PlugIns")" ]]; then
  echo "error: app extensions need their own profiles; this script does not sign them" >&2
  exit 1
fi
/usr/bin/codesign "${COMMON[@]}" --entitlements "$WORK/entitlements.plist" "$APP"
/usr/bin/codesign --verify --deep --strict "$APP"

mkdir -p "$WORK/Payload"
cp -R "$APP" "$WORK/Payload/"
rm -f "$OUT"
(cd "$WORK" && /usr/bin/ditto -c -k --norsrc --keepParent Payload "$OUT")
echo "==> Wrote $OUT"
