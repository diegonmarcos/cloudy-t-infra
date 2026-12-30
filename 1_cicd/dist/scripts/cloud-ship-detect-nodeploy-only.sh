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

# Is EVERY changed path a declared no-deploy path, outside every service, or an unconsumed _shared/ file? (exit 0 = yes, 1 = no or nothing)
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

# Second proof: what is left touches no SERVICE directory, so there is nothing to deploy (Ship
# 52708656058: a claude-mirror push, .claude/ and _dotfiles/ only, went red). A service path is
# <dir>/{build.json,src/,dist/} (covers a deleted service) or any file in a dir with a build.json.
# Without a_solutions/_shared nothing can be proven.
[ -d a_solutions/_shared ] || exit 1
own=$(printf '%s\n' "$rest" | grep -vE '^_shared/.' || true)
printf '%s\n' "$own" | grep -qE '^[^/]+/(src/|dist/|build\.json$)' && exit 1
for d in $(printf '%s\n' "$own" | grep / | cut -d/ -f1 | sort -u); do
  [ -f "a_solutions/$d/build.json" ] && exit 1
done

# _shared/ files are a no-op only when NOTHING consumes them. The engine-consumers resolver is the
# one that picked the services to ship, so asking it again cannot disagree with detect (run
# 50037246283: _shared/mesh-peers.mirror.json + sync-mesh-peers.sh, "no consumer"). An engine file
# (it fans out), a resolver warning, or any consumer at all stays unproven.
rest=$(printf '%s\n' "$rest" | grep -E '^_shared/.' || true)
[ -n "$rest" ] || exit 0
_dir=$(cd "$(dirname "$0")" && pwd)
_err=$(mktemp); trap 'rm -f "$_err"' EXIT
_out=$(printf '%s\n' "$rest" | bash "$_dir/cloud-ship-detect-engine-consumers.sh" 2>"$_err") || exit 1
[ -z "$(printf '%s' "$_out" | tr -d '[:space:]')" ] || exit 1
grep -qE 'ENGINE file|::warning' "$_err" && exit 1
exit 0
