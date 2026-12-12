#!/usr/bin/env bash
# Download the newest Fleet build from GitHub Actions and install it.
#
#   scripts/fleet-ci/install-latest.sh              # Mac app + iPhone
#   scripts/fleet-ci/install-latest.sh --mac        # only /Applications/Fleet.app
#   scripts/fleet-ci/install-latest.sh --ios        # only the iPhone
#   options: --branch <name>   newest successful run of that branch (default: any)
#            --run <id>        a specific run instead of the newest
#            --device <id>     devicectl device id (default: the paired iPhone Air)
#
# The Mac app goes through scripts/install-fleet.sh --install-only, so the
# `fleet` shim in ~/bin and the CLI check are the same as a local build. That
# step uses sudo when /Applications/Fleet.app is not writable by you.
set -euo pipefail

REPO="${FLEET_REPO:-tankxu/fleet}"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
DO_MAC=1
DO_IOS=1
BRANCH=""
RUN_ID=""
DEVICE_ID="${FLEET_IPHONE_DEVICE_ID:-}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --mac) DO_IOS=0 ;;
    --ios) DO_MAC=0 ;;
    --branch) BRANCH="$2"; shift ;;
    --run) RUN_ID="$2"; shift ;;
    --device) DEVICE_ID="$2"; shift ;;
    -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done

command -v gh >/dev/null || { echo "error: gh is not installed" >&2; exit 1; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/fleet-ci-install.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

# Prints "<run id> <branch> <sha>" of the run to download from.
pick_run() {
  local workflow="$1"
  if [[ -n "$RUN_ID" ]]; then
    gh run view "$RUN_ID" -R "$REPO" --json databaseId,headBranch,headSha \
      --jq '"\(.databaseId) \(.headBranch) \(.headSha)"'
    return
  fi
  local args=(-R "$REPO" --workflow "$workflow" --status success -L 1
    --json databaseId,headBranch,headSha
    --jq '.[0] | select(.) | "\(.databaseId) \(.headBranch) \(.headSha)"')
  [[ -n "$BRANCH" ]] && args+=(--branch "$BRANCH")
  gh run list "${args[@]}"
}

download() {
  local workflow="$1" artifact="$2" dest="$3"
  local run
  run="$(pick_run "$workflow")"
  if [[ -z "$run" ]]; then
    echo "error: no successful $workflow run${BRANCH:+ on $BRANCH} in $REPO" >&2
    exit 1
  fi
  read -r id branch sha <<<"$run"
  echo "==> $artifact from run $id ($branch @ ${sha:0:9})"
  gh run download "$id" -R "$REPO" -n "$artifact" -D "$dest"
}

if [[ "$DO_MAC" == 1 ]]; then
  download fleet-macos.yml Fleet-macos "$WORK/mac"
  # install-fleet.sh --install-only expects a derived-data layout.
  PRODUCTS="$WORK/mac/derived/Build/Products/Release"
  mkdir -p "$PRODUCTS"
  ditto -x -k "$WORK/mac/Fleet-macos.zip" "$PRODUCTS"
  codesign --verify --deep --strict "$PRODUCTS/Fleet.app"

  INSTALL=(env FLEET_DERIVED_DATA="$WORK/mac/derived" FLEET_BIN_DIR="${FLEET_BIN_DIR:-$HOME/bin}"
    "$REPO_ROOT/scripts/install-fleet.sh" --install-only)
  if [[ -w /Applications && ( ! -e /Applications/Fleet.app || -w /Applications/Fleet.app ) ]]; then
    "${INSTALL[@]}"
  else
    sudo "${INSTALL[@]}"
  fi
fi

if [[ "$DO_IOS" == 1 ]]; then
  download fleet-ios.yml Fleet-ios "$WORK/ios"
  ditto -x -k "$WORK/ios/Fleet-ios.ipa" "$WORK/ios/unzipped"
  APP="$WORK/ios/unzipped/Payload/cmux.app"
  [[ -d "$APP" ]] || { echo "error: no Payload/cmux.app in the ipa" >&2; exit 1; }

  if [[ -z "$DEVICE_ID" ]]; then
    xcrun devicectl list devices --json-output "$WORK/devices.json" >/dev/null
    DEVICE_ID="$(/usr/bin/python3 -I - "$WORK/devices.json" <<'PY'
import json, sys
devices = json.load(open(sys.argv[1]))["result"]["devices"]
for d in devices:
    hw = d.get("hardwareProperties", {})
    conn = d.get("connectionProperties", {})
    if hw.get("reality") == "physical" and hw.get("marketingName") == "iPhone Air" \
            and conn.get("pairingState") == "paired":
        print(d["identifier"])
        break
PY
)"
    if [[ -z "$DEVICE_ID" ]]; then
      echo "error: no paired iPhone Air found; pass --device <id> (see: xcrun devicectl list devices)" >&2
      exit 1
    fi
  fi

  echo "==> Installing on device $DEVICE_ID"
  xcrun devicectl device install app --device "$DEVICE_ID" "$APP"
  xcrun devicectl device process launch --device "$DEVICE_ID" com.tankxu.fleet.ios || \
    echo "warning: installed, but launching failed (phone locked?)" >&2
fi
