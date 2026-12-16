#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/scripts/cloud-ship-deploy-coalesce.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# cloud-ship-deploy-coalesce.sh — newest wins: a "Deploy → <vm>" job drops the services a NEWER
# Ship run will deploy to the same VM anyway (#2144).
#
# Why: deploys to one VM queue in FIFO order (group ship-deploy-<vm>), and every queued run is
# pinned to the commit it was triggered at. N queued runs therefore replay N stale trees one
# after another, and an older build can land over a newer compose (seen 03:44-03:46 on
# 2026-12-16, embeddings stayed down behind the replay). Once a job holds its lane it asks the
# Actions API which NEWER Ship runs (higher run id, main, same workflow) already built the VM's
# services, and skips every service one of them covers. The newer run deploys it right after,
# from the same lane, with the newest tree.
#
# A newer run COVERS service <dir> for <vm> only when ALL hold:
#   * its job "Build → <vm>" concluded success,
#   * its job "Deploy → <vm>" exists and is queued/pending/waiting/in_progress, or completed
#     with conclusion success (a failed, cancelled or skipped deploy covers nothing),
#   * its build trace (artifact trace-build-<vm>) lists <dir> with status ok.
# Anything else keeps the service: when in doubt the job deploys (never a silent skip).
#
# Env (all required unless noted):
#   GH_REPO     owner/name of the workflow repo      RUN_ID   this run's id
#   VM          matrix vm                            DIRS     space-separated services this job would deploy
#   GH_TOKEN    token with actions:read              WORKFLOW (opt.) workflow file, default ship.yml
#   GITHUB_OUTPUT (opt.)  receives dirs=<kept> go=true|false skipped=<dropped>
# Seams (the tester replaces them; each prints JSON on stdout):
#   COALESCE_RUNS_CMD                 the workflow's runs: {"workflow_runs":[...]}
#   COALESCE_JOBS_CMD  <run_id>       that run's jobs:     {"jobs":[...]}
#   COALESCE_TRACE_CMD <run_id> <vm>  the build trace of <vm> in that run (empty when none)
# Opt-out: SHIP_NO_COALESCE=true keeps every service (an explicit re-deploy of an older tree).
set -uo pipefail

: "${VM:?VM}" "${RUN_ID:?RUN_ID}" "${DIRS=}"
GH_REPO="${GH_REPO:-}"
WORKFLOW="${WORKFLOW:-ship.yml}"

out() { [ -n "${GITHUB_OUTPUT:-}" ] && echo "$1" >> "$GITHUB_OUTPUT"; echo "[coalesce] output $1"; }

finish() { # <kept> <dropped>
  kept="$(printf '%s' "$1" | xargs)"; dropped="$(printf '%s' "$2" | xargs)"
  out "dirs=$kept"; out "skipped=$dropped"
  if [ -n "$kept" ]; then out "go=true"; else out "go=false"; fi
  exit 0
}

[ -n "$DIRS" ] || finish "" ""
if [ "${SHIP_NO_COALESCE:-}" = "true" ]; then
  echo "[coalesce] SHIP_NO_COALESCE=true: every service stays"
  finish "$DIRS" ""
fi

api() { gh api "$@"; }
runs_json() {
  if [ -n "${COALESCE_RUNS_CMD:-}" ]; then $COALESCE_RUNS_CMD
  else api "repos/$GH_REPO/actions/workflows/$WORKFLOW/runs?branch=main&per_page=100"; fi
}
jobs_json() {
  if [ -n "${COALESCE_JOBS_CMD:-}" ]; then $COALESCE_JOBS_CMD "$1"
  else api "repos/$GH_REPO/actions/runs/$1/jobs?filter=latest&per_page=100"; fi
}
trace_json() { # <run_id> <vm>
  if [ -n "${COALESCE_TRACE_CMD:-}" ]; then $COALESCE_TRACE_CMD "$1" "$2"; return; fi
  local aid tmp
  aid=$(api "repos/$GH_REPO/actions/runs/$1/artifacts?name=trace-build-$2&per_page=1" \
        --jq '.artifacts[0] | select(. != null and .expired == false) | .id' 2>/dev/null) || return 0
  [ -n "$aid" ] || return 0
  tmp="$(mktemp -d)" || return 0
  if api "repos/$GH_REPO/actions/artifacts/$aid/zip" > "$tmp/t.zip" 2>/dev/null && unzip -qo "$tmp/t.zip" -d "$tmp" 2>/dev/null; then
    cat "$tmp/$2.json" 2>/dev/null || true
  fi
  rm -rf "$tmp"
}

RUNS="$(runs_json 2>/dev/null)" || RUNS=""
if ! printf '%s' "$RUNS" | jq -e '.workflow_runs' >/dev/null 2>&1; then
  echo "::warning::[coalesce] could not list $WORKFLOW runs; every service stays"
  finish "$DIRS" ""
fi

# Newer runs that could still deploy: higher id, not already failed/cancelled/skipped as a whole.
NEWER="$(printf '%s' "$RUNS" | jq -r --argjson me "$RUN_ID" '
  [.workflow_runs[] | select(.id > $me)
   | select((.conclusion // "") as $c | ($c != "cancelled" and $c != "failure" and $c != "skipped" and $c != "timed_out" and $c != "startup_failure"))
   | .id] | sort | .[]')"

COVERED=""   # "<dir> <run>" lines
for r in $NEWER; do
  J="$(jobs_json "$r" 2>/dev/null)" || continue
  printf '%s' "$J" | jq -e '.jobs' >/dev/null 2>&1 || continue
  BUILD_OK="$(printf '%s' "$J" | jq -r --arg n "Build → $VM" '[.jobs[] | select(.name == $n) | select(.status == "completed" and .conclusion == "success")] | length')"
  DEPLOY_OK="$(printf '%s' "$J" | jq -r --arg n "Deploy → $VM" '
    [.jobs[] | select(.name == $n)
     | select((.status == "queued" or .status == "pending" or .status == "waiting" or .status == "in_progress")
              or (.status == "completed" and .conclusion == "success"))] | length')"
  if [ "${BUILD_OK:-0}" -lt 1 ] || [ "${DEPLOY_OK:-0}" -lt 1 ]; then
    echo "[coalesce] run $r does not cover $VM (build ok: ${BUILD_OK:-0}, live/ok deploy: ${DEPLOY_OK:-0})"
    continue
  fi
  T="$(trace_json "$r" "$VM" 2>/dev/null)"
  OKDIRS="$(printf '%s' "$T" | jq -r '.services[]? | select(.status == "ok") | .dir' 2>/dev/null)"
  [ -n "$OKDIRS" ] || { echo "[coalesce] run $r: no readable build trace for $VM, covers nothing"; continue; }
  for d in $DIRS; do
    printf '%s\n' "$OKDIRS" | grep -qxF "$d" && COVERED="$COVERED
$d $r"
  done
done

KEPT=""; DROPPED=""
for d in $DIRS; do
  by="$(printf '%s\n' "$COVERED" | awk -v d="$d" '$1 == d {print $2; exit}')"
  if [ -n "$by" ]; then
    echo "::notice::[coalesce] $VM: skip $d, newer run $by built it and deploys it from this lane (newest wins)"
    DROPPED="$DROPPED $d"
  else
    echo "[coalesce] $VM: keep $d (no newer run covers it)"
    KEPT="$KEPT $d"
  fi
done
finish "$KEPT" "$DROPPED"
