#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/scripts/cloud-ship-deployed-sha.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# Deployed-sha marker helper for change detection.
#
# Ship decides what to deploy by diffing the push (or the last cloud-u-containers
# commit) against its base. A deploy that FAILED is therefore never retried: the
# next run's base has already moved past it ("SKIP caddy (unchanged)"). The fix
# is a per-VM, per-service marker of the last SUCCESSFULLY deployed a_solutions
# commit, kept on the VM at ~/.ship-deployed/<dir>, written only after a green
# deploy. A service the diff calls unchanged is still shipped when it differs
# from its marker.
#
#   retry <a_solutions-dir> <service-dir> <marker-sha> <head-sha>
#       exit 0 (prints "retry") if the service changed between marker and head.
#       exit 1 when there is no usable marker (never mass-deploy on rollout),
#       marker == head, nothing under the service changed, or <head> is not current (below).
#   current <a_solutions-dir> <service-dir> <head-sha>
#       exit 0 when the service (and _shared) at <head> equal CURRENT origin main and no render is still owed, so
#       building <head> builds main's render. exit 1 (says why on stderr) otherwise or if unreadable. A RETRY adds a
#       service the run did not list, so it must pass this: run 51260767227, pinned to an apply-era tree,
#       retried cloud-mail-intel-api ten minutes after main had gone back to shadow and deployed apply.
#   lookup <markers-text> <service-dir>
#       markers-text is "<dir>:<sha>" lines (one ssh round trip per VM).
#   read <vm>
#       the markers text, one ssh round trip. A failed read is NEVER silent (#2105): rc 255 / no route
#       prints a ::warning:: on stderr naming the consequence. Always exits 0 (a read must not fail a ship).
#   registry-stale <service-build.sh>
#       the Build job has no route to the VM, so it cannot read markers (#2105). It asks the registry instead,
#       through the engine's src-fresh verb (same hash + same predicate as the provenance check).
#       exit 0 + "stale: <why>" when the image does not carry the source; exit 1 when fresh or unknowable
#       (unknowable prints a ::warning:: on stderr).
set -u
is_current() { # <a_solutions> <service-dir> <head>
  if ! git -C "$1" fetch -q origin main 2>/dev/null; then
    echo "::warning::$2: current main could not be read; not retrying from the run's pinned tree" >&2; return 1
  fi
  git -C "$1" diff --quiet "$3" FETCH_HEAD -- "$2/src" "$2/dist" "$2/build.json" _shared \
    ':(exclude)_shared/test' ':(exclude)_shared/lint' 2>/dev/null \
    || { echo "::notice::$2: main has a newer tree than this run's ${3}; not retrying the old one (the newer push ships it)" >&2; return 1; }
  # the same tree can still be src ahead of its render: there is nothing of main's to build until render-dist lands
  # (runs 51265127681/51265650022 retried am-api that way and went red on the drift guard). One definition: detect-unrendered.
  git -C "$1" fetch -q origin '+refs/courier/*:refs/courier/*' 2>/dev/null || true
  local waiting
  waiting=$(SHIP_RENDER_PENDING=1 bash "$(dirname "${BASH_SOURCE[0]}")/cloud-ship-detect-unrendered.sh" "$1") \
    || { echo "::warning::$2: pending renders could not be read; not retrying" >&2; return 1; }
  case " $waiting " in *" $2 "*) echo "::notice::$2: waiting for its render; not retrying (the render dispatches its own Ship)" >&2; return 1 ;; esac
}
case "${1:-}" in
  current)
    is_current "${2:?}" "${3:?}" "${4:?}" || exit 1 ;;
  retry)
    as="${2:?}" dir="${3:?}" marker="${4:-}" head="${5:?}"
    [ -n "$marker" ] && [ "$marker" != "$head" ] || exit 1
    git -C "$as" cat-file -e "${marker}^{commit}" 2>/dev/null || exit 1
    # only forward: a tree older than (or unrelated to) what is deployed is not a retry, it is a downgrade
    # (run 51180538727 put gdelt's pre-cutover compose over the live one)
    git -C "$as" merge-base --is-ancestor "$marker" "$head" 2>/dev/null || exit 1
    git -C "$as" diff --name-only "$marker" "$head" -- "$dir/src" "$dir/dist" "$dir/build.json" 2>/dev/null | grep -q . || exit 1
    is_current "$as" "$dir" "$head" || exit 1
    echo retry ;;
  lookup)
    printf '%s\n' "${2:-}" | awk -F: -v d="${3:?}" '$1==d {print $2; exit}' ;;
  read)
    vm="${2:?}"; _rc=0
    # shellcheck disable=SC2086
    out="$(ssh ${SSH_OPTS:-} "$vm" 'cd ~/.ship-deployed 2>/dev/null && grep -r "" .; exit 0' 2>/dev/null)" || _rc=$?
    if [ "$_rc" -ne 0 ]; then
      echo "::warning::deployed-sha markers NOT read from $vm (ssh exit $_rc): the retry-after-failed-deploy check is OFF in this job; images are judged by their registry src-hash instead" >&2
      exit 0
    fi
    printf '%s\n' "$out" | sed 's|^\./||' ;;
  registry-stale)
    bs="${2:?}"; _rc=0
    out="$(bash "$bs" src-fresh 2>&1)" || _rc=$?
    last="$(printf '%s\n' "$out" | tail -n 1)"
    case "$_rc" in
      1) echo "stale: $last"; exit 0 ;;
      0) exit 1 ;;
      *) echo "::warning::registry provenance of $(basename "$(dirname "$bs")") could not be checked (exit $_rc: $last); not rebuilding on a guess, Deploy provenance still guards it" >&2; exit 1 ;;
    esac ;;
  superseded)
    # <a_solutions> <marker-sha> <head-sha> <marker-run-id> <this-run-id>: rc 0 (prints why) when deploying would
    # put something older over the service's last successful deploy. Either proof is enough: the deployed commit is a
    # strict descendant of this run's (a NEWER run can be pinned to an OLDER commit), or a run with a higher id
    # deployed it (same commit, newer infra config). Unknown is never superseded.
    as="${2:?}" marker="${3:-}" head="${4:-}" mrun="${5:-}" run="${6:-}"
    if [ -n "$marker" ] && [ -n "$head" ] && [ "$marker" != "$head" ] && git -C "$as" merge-base --is-ancestor "$head" "$marker" 2>/dev/null; then
      echo "commit ${marker} is already deployed, newer than this run's ${head}"; exit 0
    fi
    case "$mrun:$run" in
      *[!0-9:]*|:*|*:) exit 1 ;;
    esac
    [ "$mrun" -gt "$run" ] || exit 1
    echo "run $mrun deployed it, newer than this run $run" ;;
  *) echo "usage: $0 current|retry|lookup|read|registry-stale|superseded ..." >&2; exit 2 ;;
esac
