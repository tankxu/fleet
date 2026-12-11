#!/usr/bin/env bash
# Import the signing certificate from FLEET_SIGNING_CERT_P12_BASE64 /
# FLEET_SIGNING_CERT_PASSWORD into a throwaway keychain for this job.
#
# Never prints either value. The decoded .p12 lives in RUNNER_TEMP for the
# few lines it takes to import it, and fleet-ci/delete-signing-keychain.sh
# removes the keychain at the end of the job.
set -euo pipefail

: "${FLEET_SIGNING_CERT_P12_BASE64:?missing}"
: "${FLEET_SIGNING_CERT_PASSWORD:?missing}"

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KEYCHAIN="$RUNNER_TEMP/fleet-signing.keychain-db"
P12="$RUNNER_TEMP/fleet-signing.p12"
KEYCHAIN_PASSWORD="$(uuidgen)"

umask 077
printf '%s' "$FLEET_SIGNING_CERT_P12_BASE64" | base64 --decode > "$P12"
trap 'rm -f "$P12"' EXIT

security create-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
security set-keychain-settings -lut 3600 "$KEYCHAIN"
security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
security import "$P12" -k "$KEYCHAIN" -P "$FLEET_SIGNING_CERT_PASSWORD" \
  -T /usr/bin/codesign -T /usr/bin/security >/dev/null
# Intermediates, vendored so the chain builds without a network fetch:
# Apple Development certs chain through WWDR G3+ (scripts/fleet-ci/apple-wwdr),
# Developer ID ones through scripts/apple-developer-id-certs.
for cer in "$HERE"/apple-wwdr/*.cer "$HERE"/../apple-developer-id-certs/*.cer; do
  [[ -f "$cer" ]] && security add-certificates -k "$KEYCHAIN" "$cer" 2>/dev/null || true
done
security set-key-partition-list -S apple-tool:,apple: -s -k "$KEYCHAIN_PASSWORD" "$KEYCHAIN" >/dev/null
security list-keychains -d user -s "$KEYCHAIN" $(security list-keychains -d user | tr -d '"')

echo "Signing identities available to this job:"
security find-identity -v -p codesigning "$KEYCHAIN" | sed -E 's/[0-9A-F]{40}/<sha1>/'
