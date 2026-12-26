#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/scripts/cloud-ship-detect-pending-tip.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# cloud-ship-detect-pending-tip.sh — for a Ship that no containers dispatch pinned (manual, push, gen-configs'
# workflow_run): move the containers checkout to main's tip and print the services still waiting for their render
# (cloud-ship-detect-unrendered.sh), which Ship then leaves to their render's own Ship. Without it such a run built a
# src push whose render had not landed and the drift guard refused it (runs 51915928942, 51928901390).
#
#   usage: cloud-ship-detect-pending-tip.sh <containers checkout>     env: GH_TOKEN
#
# Order matters: renders are counted BEFORE the tip and markers are fetched, so a render no longer counted as pending
# has already landed in what is fetched.
set -euo pipefail
repo=${1:?containers checkout}
pending=0
for st in queued in_progress pending; do
  n=$(gh api "repos/diegonmarcos/cloudy-u-containers/actions/runs?status=$st&per_page=100" \
    --jq '[.workflow_runs[] | select(.path | test("/(render-dist|dispatch-cloud-infra)\\.yml"))] | length' 2>/dev/null) || n=0
  pending=$((pending + ${n:-0}))
done
git -C "$repo" fetch -q origin +refs/heads/main:refs/remotes/origin/main '+refs/courier/*:refs/courier/*'
git -C "$repo" checkout -q --detach refs/remotes/origin/main
SHIP_RENDER_PENDING=$pending bash "$(dirname "$0")/cloud-ship-detect-unrendered.sh" "$repo"
