#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/scripts/cloud-ship-hm-content-consent.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# ╔════════════════════════════════════════════════════════════════════╗
# ║ cloud-ship-hm-content-consent.sh — is every b_infra change that a  ║
# ║ home-manager deploy would put on <vm> consented?                   ║
# ║                                                                    ║
# ║ Usage:                                                             ║
# ║   cloud-ship-hm-content-consent.sh base  <vm> <run_id>             ║
# ║     prints the source revision last DEPLOYED to <vm> by an older   ║
# ║     run of this workflow (its Ship step succeeded for that VM);    ║
# ║     prints nothing when none is found; exit 3 on an API failure.   ║
# ║   cloud-ship-hm-content-consent.sh check <vm> <base>               ║
# ║     every commit in base..HEAD (merges by their FULL range, not    ║
# ║     first parent) that touches a b_infra path <vm>'s build reads   ║
# ║     must carry B_INFRA_DEPLOY_MARKER. exit 0 = consented, exit 1 = ║
# ║     refused (each unconsented commit named), exit 3 = base is not  ║
# ║     an ancestor of HEAD, exit 4 = HEAD is an ancestor of base (a   ║
# ║     newer revision is already live; gate holds with exit 10).      ║
# ║   cloud-ship-hm-content-consent.sh gate  <vm> <run_id>             ║
# ║     base + check. Unconsented commits = exit 10 (delivery held,    ║
# ║     not a failure). FAIL CLOSED: no deployed revision found, or a  ║
# ║     range that cannot be computed, refuses as a failure (exit 1).  ║
# ║                                                                    ║
# ║ Why (#2025): the gate decided consent from HEAD^..HEAD of the      ║
# ║ upstream head only. A gen-configs refresh commit changes only the  ║
# ║ consolidated artifact (path-relevance "input", no marker needed),  ║
# ║ but the build ships repo HEAD, so an earlier unmarked b_infra      ║
# ║ commit rode along: 2026-12-01 run 46625577726 put 3eea40f (wg0     ║
# ║ spoke peers, no [deploy-fleet]) on oci-apps and blackholed it from ║
# ║ oci-mail/oci-analytics for ~22 h. The marker gated the TRIGGER,    ║
# ║ not the CONTENT. Consent is now decided on the content: what       ║
# ║ changed since the revision that is actually live on the VM.        ║
# ║                                                                    ║
# ║ Deployed revision: the Record step of ship-home-manager.yml emits  ║
# ║ the notice "hm-deployed-source <vm> <sha>" after a successful Ship ║
# ║ step. Runs older than that step: a push or workflow_dispatch run   ║
# ║ checked out its own head_sha, so that is used; a workflow_run run  ║
# ║ checked out the UPSTREAM head (not its own head_sha) and is never  ║
# ║ guessed, so the search goes further back (stricter, never looser). ║
# ║ workflow_dispatch needs confirm_fleet_deploy=true, which consents  ║
# ║ to the whole content; that is the owner's way to clear a refusal.  ║
# ║ Test: 9_others/test/test_hm_content_consent.sh                     ║
# ╚════════════════════════════════════════════════════════════════════╝
set -Eeuo pipefail

MODE="${1:?mode required: base|check|gate}"
VM="${2:?vm required as argument 2}"
ARG="${3:?run id (base|gate) or base sha (check) required as argument 3}"
RECORD_TAG="hm-deployed-source"
MAX_RUNS="${HM_CONSENT_MAX_RUNS:-60}"

api() {  # $1 = API path; fixtures: HM_CONSENT_FIXTURES/<path with / -> _>.json
  if [ -n "${HM_CONSENT_FIXTURES:-}" ]; then
    local f="$HM_CONSENT_FIXTURES/$(printf '%s' "$1" | tr '/?=&' '____').json"
    [ -f "$f" ] && cat "$f" || echo '{}'
    return 0
  fi
  : "${GH_TOKEN:?GH_TOKEN required}" "${GITHUB_REPOSITORY:?}"
  curl -fsS -H "Authorization: Bearer $GH_TOKEN" -H "Accept: application/vnd.github+json" \
    "https://api.github.com/repos/$GITHUB_REPOSITORY/$1"
}

# A b_infra path <vm>'s build reads: everything under b_infra/ except another
# VM's own nixhm-sudo-<other>/ tree (that VM's consent, not this one's).
vm_paths() {  # stdin: paths -> stdout: paths that need consent for $VM
  awk -v vm="$VM" '
    /^b_infra\// {
      if (match($0, /^b_infra\/nixhm-sudo-[^\/]+\//)) {
        d = substr($0, 20, RLENGTH - 20)
        if (d == vm) print
      } else print
    }'
}

find_base() {
  local runs ids id ev head jobs job sha
  runs=$(api "actions/workflows/${HM_WORKFLOW_FILE:-ship-home-manager.yml}/runs?branch=main&per_page=100") \
    || { echo "::warning::content-consent: cannot list runs" >&2; return 3; }
  ids=$(printf '%s' "$runs" | jq -r --argjson me "$ARG" --argjson n "$MAX_RUNS" '
    [(.workflow_runs // [])[] | select(.id < $me) | select(.status == "completed")]
    | sort_by(-.id) | .[:$n][] | "\(.id) \(.event) \(.head_sha)"') || return 3
  while read -r id ev head; do
    [ -n "$id" ] || continue
    jobs=$(api "actions/runs/$id/jobs?per_page=100") || return 3
    job=$(printf '%s' "$jobs" | jq -r --arg vm "$VM" '
      [(.jobs // [])[] | select(.name == $vm)
       | select(any((.steps // [])[]; .name == "Ship" and .conclusion == "success"))]
      | first | .id // empty') || return 3
    [ -n "$job" ] || continue
    sha=$(api "check-runs/$job/annotations" | jq -r --arg t "$RECORD_TAG $VM " '
      [(if type == "array" then .[] else empty end) | .message // "" | select(startswith($t))
       | ltrimstr($t) | select(test("^[0-9a-f]{40}$"))] | first // empty') || return 3
    if [ -z "$sha" ]; then
      case "$ev" in
        push|workflow_dispatch) sha="$head" ;;
        *) continue ;;  # workflow_run: the checked-out upstream head is unknown
      esac
    fi
    printf '%s\n' "$sha"; return 0
  done <<< "$ids"
  return 0
}

check_range() {  # $1 = base
  local base="$1" marker bad=0 n=0 c paths
  marker="${B_INFRA_DEPLOY_MARKER:?B_INFRA_DEPLOY_MARKER must be set}"
  if ! git cat-file -e "$base^{commit}" 2>/dev/null || ! git merge-base --is-ancestor "$base" HEAD 2>/dev/null; then
    git fetch -q --no-tags --deepen=300 origin "$(git rev-parse HEAD)" 2>/dev/null || true
    if ! git merge-base --is-ancestor "$base" HEAD 2>/dev/null; then
      git fetch -q --no-tags --unshallow origin 2>/dev/null || true
      git merge-base --is-ancestor "$base" HEAD 2>/dev/null \
        || {
          if git merge-base --is-ancestor HEAD "$base" 2>/dev/null; then
            echo "::warning::content-consent: HEAD $(git rev-parse HEAD) is older than the deployed revision $base — superseded, deploying it would downgrade $VM" >&2
            return 4
          fi
          echo "::error::content-consent: deployed revision $base is not an ancestor of HEAD" >&2; return 3; }
    fi
  fi
  # Every commit in the range, side branches of merges included. A merge's own
  # content is what it changes against ALL its parents (--cc): an evil merge
  # is checked, a clean merge adds nothing beyond its side commits.
  while IFS= read -r c; do
    [ -n "$c" ] || continue
    if [ "$(git rev-list --parents -n1 "$c" | wc -w)" -gt 2 ]; then
      paths=$(git diff-tree --cc --no-commit-id --name-only "$c" | vm_paths)
    else
      paths=$(git diff-tree --root --no-commit-id --name-only -r "$c" | vm_paths)
    fi
    [ -n "$paths" ] || continue
    n=$((n + 1))
    if ! git log -1 --format=%B "$c" | grep -qF -- "$marker"; then
      bad=$((bad + 1))
      echo "::warning::content-consent: $c touches $(printf '%s\n' "$paths" | head -1) without '$marker' — not consented for $VM" >&2
    fi
  done < <(git rev-list "$base..HEAD")
  if [ "$bad" -gt 0 ]; then
    echo "::warning::home-manager deploy of $VM REFUSED (#2025): $bad unconsented b_infra commit(s) since the deployed revision $base. Ship it with workflow_dispatch vm=$VM confirm_fleet_deploy=true once the change is wanted." >&2
    return 1
  fi
  echo "consented $n b_infra commit(s) since $base"
}

case "$MODE" in
  base) find_base ;;
  check) check_range "$ARG" ;;
  gate)
    rc=0; base=$(find_base) || rc=$?
    if [ "$rc" -ne 0 ] || [ -z "$base" ]; then
      echo "::error::home-manager deploy of $VM REFUSED (#2025, fail-closed): the revision live on $VM cannot be determined (rc=$rc), so the content cannot be shown to be consented. Ship it with workflow_dispatch vm=$VM confirm_fleet_deploy=true." >&2
      exit 1
    fi
    rc=0; check_range "$base" || rc=$?
    case "$rc" in
      0) ;;
      1) exit 10 ;;  # unconsented commits: the delivery is held
      4) exit 10 ;;  # a newer revision is already live: held, never downgraded
      *) exit 1 ;;
    esac
    ;;
  *) echo "::error::content-consent: unknown mode '$MODE'" >&2; exit 2 ;;
esac
