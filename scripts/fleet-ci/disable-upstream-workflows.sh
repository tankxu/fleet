#!/usr/bin/env bash
# Disable, in the Fleet repo on GitHub, every workflow except Fleet's own.
#
# The workflows inherited from cmux target manaflow's self-hosted runners
# (blacksmith/warp/depot), upstream secrets, and upstream release channels.
# In tankxu/fleet their schedules (nightly, TestFlight every 20 minutes, ...)
# only queue jobs that never find a runner. Disabling is a repository setting,
# not a file change, so the workflow files stay identical to upstream and
# merges from manaflow-ai/cmux keep applying cleanly.
#
#   scripts/fleet-ci/disable-upstream-workflows.sh           # dry run: list
#   scripts/fleet-ci/disable-upstream-workflows.sh --apply   # disable them
#
# Re-run after merging upstream: new upstream workflow files start enabled.
set -euo pipefail

REPO="${FLEET_REPO:-tankxu/fleet}"
KEEP_RE='^\.github/workflows/fleet-[^/]+\.ya?ml$'
APPLY=0
[[ "${1:-}" == "--apply" ]] && APPLY=1

gh api "repos/$REPO/actions/workflows" --paginate \
  --jq '.workflows[] | select(.state == "active") | "\(.id)\t\(.path)\t\(.name)"' |
while IFS=$'\t' read -r id path name; do
  if [[ "$path" =~ $KEEP_RE ]]; then
    echo "keep     $path"
    continue
  fi
  if [[ "$APPLY" == 1 ]]; then
    gh api -X PUT "repos/$REPO/actions/workflows/$id/disable" >/dev/null
    echo "disabled $path ($name)"
  else
    echo "would disable $path ($name)"
  fi
done
