#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/scripts/cloud-ship-orchestrate-homemanager.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# ── Deploy home-manager to a VM ──
# Usage: ship-home-manager.sh <vm-alias>
#   Omit vm to deploy to all VMs
set -euo pipefail

VM="${1:-}"
REPO_ROOT="${GITHUB_WORKSPACE:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
cd "$REPO_ROOT"

# The builder container re-syncs this checkout to origin/main before this script runs.
# HM_SOURCE_SHA is the revision the consent gate judged (#2025): build that one, nothing newer.
if [ -n "${HM_SOURCE_SHA:-}" ]; then
  git checkout -q --detach "$HM_SOURCE_SHA" || { echo "::error::cannot check out the gated revision $HM_SOURCE_SHA" >&2; exit 1; }
  echo "building the gated revision $(git rev-parse HEAD)"
fi

VMS="${VM:-gcp-proxy gcp-t4 oci-mail oci-analytics oci-apps}"
OK=0; FAIL=0

for vm in $VMS; do
  HM_DIR="b_infra/nixhm-sudo-${vm}"
  if [ ! -d "$HM_DIR" ]; then
    echo "SKIP $vm (no home-manager dir)"
    continue
  fi
  echo "── Ship home-manager: $vm ──"
  if bash "${HM_DIR}/build.sh" "${HM_MODE:-ship}"; then
    echo "OK $vm"
    OK=$((OK + 1))
  else
    echo "FAIL $vm (exit $?)"
    FAIL=$((FAIL + 1))
  fi
done

echo "Home-manager: $OK ok, $FAIL failed"
[ "$FAIL" -gt 0 ] && exit 1
exit 0
