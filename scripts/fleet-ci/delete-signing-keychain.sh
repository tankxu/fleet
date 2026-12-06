#!/usr/bin/env bash
# Counterpart of import-signing-cert.sh; safe to run when nothing was imported.
set -uo pipefail
security delete-keychain "$RUNNER_TEMP/fleet-signing.keychain-db" >/dev/null 2>&1 || true
rm -f "$RUNNER_TEMP/fleet-signing.p12" "$RUNNER_TEMP"/fleet-*.mobileprovision
