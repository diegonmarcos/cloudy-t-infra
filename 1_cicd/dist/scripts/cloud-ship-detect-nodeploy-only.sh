#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/scripts/cloud-ship-detect-nodeploy-only.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# Is EVERY changed path a declared no-deploy path, or a _shared/ file nothing consumes? (exit 0 = yes, 1 = no or nothing)
#
# Why a script: ship.yml's detect `run:` block sits at GHA's 21000-char expression
# ceiling (see 67f9f450d); inlining this pushed it over and the workflow failed at
# instantiation with zero jobs. The dirs are data: 1_cicd/src/ship-no-deploy-paths.json.
#
# Usage: cloud-ship-detect-nodeploy-only.sh < <changed-paths>   (ship.yml's $SUB_CHANGED)
#   cwd must be the cloud-infra checkout.
set -eu
# Regex-escaped so a "." in a declared path (.github) matches only itself.
re=$(jq -r '[(.dirs[] | gsub("\\."; "\\.") + "/.*"), ((.files // [])[] | gsub("\\."; "\\."))] | join("|")' 1_cicd/src/ship-no-deploy-paths.json)
paths=$(grep -v '^$' || true)
[ -n "$paths" ] || exit 1
rest=$(printf '%s\n' "$paths" | grep -vxE "($re)" || true)
[ -n "$rest" ] || exit 0

# Second proof: what is left may be _shared/ files that NOTHING consumes. The engine-consumers
# resolver is the same one that picked the services to ship, so asking it again cannot disagree
# with detect: a data/helper file that no service names (e.g. a generated mirror only a guard
# reads) ships nothing, and a dispatch made of such files is a proven no-op rather than a missed
# change (run 50037246283: _shared/mesh-peers.mirror.json + sync-mesh-peers.sh, "no consumer").
# Anything else stays unproven: a non-_shared path, an engine file (it fans out), a resolver
# warning (a_solutions absent or unpopulated), or any consumer at all.
printf '%s\n' "$rest" | grep -qvE '^_shared/.' && exit 1
_dir=$(cd "$(dirname "$0")" && pwd)
_err=$(mktemp); trap 'rm -f "$_err"' EXIT
_out=$(printf '%s\n' "$rest" | bash "$_dir/cloud-ship-detect-engine-consumers.sh" 2>"$_err") || exit 1
[ -z "$(printf '%s' "$_out" | tr -d '[:space:]')" ] || exit 1
grep -qE 'ENGINE file|::warning' "$_err" && exit 1
exit 0
