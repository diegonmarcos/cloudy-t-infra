#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_hm_gate_held_delivery.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# test_hm_gate_held_delivery.sh — a consent refusal of an AUTOMATIC
# home-manager delivery deploys nothing and is not reported as a failure; a
# consented delivery proceeds; a gate fault still fails.
#
# The Gate step is taken from the workflow source and EXECUTED (with the real
# consent scripts) on a fixture repo, the way Actions runs it (bash -e).
set -uo pipefail
REPO_ROOT="${GITHUB_WORKSPACE:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
SCRIPTS="$REPO_ROOT/1_cicd/src/scripts"
WF_SRC="$REPO_ROOT/1_cicd/src/cicd/ship-home-manager.yml"
WF_GEN="$REPO_ROOT/.github/workflows/ship-home-manager.yml"
command -v jq >/dev/null || { echo "::error::needs jq"; exit 1; }
FAIL=0; PASS=0
ck() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "  ok   $1"; else FAIL=$((FAIL+1)); echo "  FAIL $1 (want '$3', got '$2')"; fi; }
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
echo "── home-manager held delivery ──"

gate_of() {  # $1 = workflow: the Gate step's run block, Actions expressions filled in
  awk '/^        id: gate$/{g=1} g && /^        run: \|$/{r=1; next} r && /^      [-#]/{exit} r' "$1" \
    | sed -e 's/^          //' \
          -e 's/\${{ inputs\.vm }}//g' -e "s/\\\${{ matrix\\.vm }}/${GATE_VM:-oci-apps}/g" \
          -e "s/\\\${{ github\\.event_name }}/$2/g" -e 's/\${{ github\.run_id }}/99/g' \
          -e 's/\${{ inputs\.confirm_fleet_deploy }}/false/g' -e 's/\${{ inputs\.include_opt_in_vms }}/false/g'
}

fx() { cat > "$1/$(printf '%s' "$2" | tr '/?=&' '____').json"; }

repo() {  # $1 = dir, $2 = message of the b_infra commit; leaves HEAD on it, c0 deployed on oci-apps
  mkdir -p "$1/.github/workflows/scripts" "$1/b_infra/nixhm-sudo-oci-apps" "$1.fx" && cd "$1" || return
  git init -q -b main . && git config user.email t@t && git config user.name t
  echo a > b_infra/nixhm-sudo-oci-apps/a.nix
  git add b_infra && git commit -qm c0; local c0; c0=$(git rev-parse HEAD)
  echo b > b_infra/nixhm-sudo-oci-apps/b.nix; git add b_infra; git commit -qm "$2"
  fx "$1.fx" 'actions/workflows/ship-home-manager.yml/runs?branch=main&per_page=100' \
    <<<"{\"workflow_runs\":[{\"id\":60,\"event\":\"workflow_dispatch\",\"status\":\"completed\",\"conclusion\":\"success\",\"head_sha\":\"$c0\"}]}"
  fx "$1.fx" 'actions/runs/60/jobs?per_page=100' <<<'{"jobs":[{"id":600,"name":"oci-apps","steps":[{"name":"Ship","conclusion":"success"}]}]}'
  echo '{"workflow_runs":[]}' > "$1.runs"
}

run_gate() {  # $1 = gate script, $2 = event, $3 = commit message, $4 = head message in the payload, $5 = scripts dir
  local d="$TMP/r-$RANDOM$RANDOM"
  repo "$d" "$3"
  cp "$5"/cloud-ship-{hm-vm-optin,hm-supersede-range,hm-content-consent,b-infra-deploy-authorization}.sh .github/workflows/scripts/
  # path relevance has its own tester; here the commit under judgement is relevant
  echo 'cat >/dev/null; echo "code b_infra/nixhm-sudo-oci-apps/b.nix"' > .github/workflows/scripts/cloud-ship-hm-path-relevance.sh
  jq -n --arg m "$4" '{commits:[{id:"c1",message:$m,added:["b_infra/nixhm-sudo-oci-apps/b.nix"],modified:[],removed:[]}],
    workflow_run:{head_commit:{message:$m}}}' > "$d.event"
  : > "$d.out"; : > "$d.sum"
  GITHUB_OUTPUT="$d.out" GITHUB_STEP_SUMMARY="$d.sum" GITHUB_EVENT_PATH="$d.event" HM_OPT_IN_VMS="${OPTIN_VMS-oci-mail}" \
    B_INFRA_DEPLOY_MARKER='[deploy-fleet]' HM_CONSENT_FIXTURES="$d.fx" HM_RANGE_RUNS_JSON="$d.runs" \
    bash -e "$1" > "$d.log" 2>&1
  RC=$?
  SKIP=$(sed -n 's/^skip=//p' "$d.out" | tail -1); HELD=$(sed -n 's/^held=//p' "$d.out" | tail -1)
  SUM=$(cat "$d.sum")
  cd "$REPO_ROOT" || return
}

suite() {  # $1 = workflow, $2 = scripts dir
  local ev g="$TMP/gate-$RANDOM$RANDOM.sh"
  for ev in push workflow_run; do
    gate_of "$1" "$ev" > "$g"
    run_gate "$g" "$ev" "unmarked change" "unmarked change" "$2"
    ck "$ev refused: job does not fail" "$RC" "0"
    ck "$ev refused: nothing deploys (skip=true)" "$SKIP" "true"
    ck "$ev refused: reported as held" "$HELD" "true"
    ck "$ev refused: summary says nothing was deployed" "$(grep -c 'DELIVERY HELD, NOTHING DEPLOYED' <<<"$SUM")" "1"
    run_gate "$g" "$ev" "change [deploy-fleet]" "change [deploy-fleet]" "$2"
    ck "$ev consented: proceeds" "$RC/$SKIP/$HELD" "0/false/"
  done
  # the trigger alone refuses (the content since the deployed revision is consented)
  for ev in push workflow_run; do
    gate_of "$1" "$ev" > "$g"
    run_gate "$g" "$ev" "change [deploy-fleet]" "unmarked trigger" "$2"
    ck "$ev unmarked trigger: held, not deployed, not failed" "$RC/$SKIP/$HELD" "0/true/true"
  done
  # the trigger is marked, the content it would ship is not (#2025)
  gate_of "$1" workflow_run > "$g"
  run_gate "$g" workflow_run "unmarked content" "trigger [deploy-fleet]" "$2"
  ck "unconsented content: held, not deployed, not failed" "$RC/$SKIP/$HELD" "0/true/true"
  # a fault is not a refusal
  local broken="$TMP/broken-$RANDOM$RANDOM"; mkdir -p "$broken"; cp "$2"/*.sh "$broken/"; printf '%s\n' '[ "$1" = pin ] && exec git rev-parse HEAD' 'exit 2' > "$broken/cloud-ship-hm-content-consent.sh"
  run_gate "$g" workflow_run "change [deploy-fleet]" "change [deploy-fleet]" "$broken"
  ck "consent script fault: job fails, nothing marked to deploy" "$([ "$RC" -ne 0 ] && echo red)/$SKIP" "red/"

  # every matrix VM: the checkout's consent script is called once, as `gate <vm> <run_id>`, and nothing else
  # (run 51953307000: the workflow asked an older checked-out script for a mode it did not have)
  local vm d stub
  for vm in $(cd "$REPO_ROOT/b_infra" && ls -d nixhm-sudo-* | sed 's/^nixhm-sudo-//'); do
    stub="$TMP/stub-$RANDOM$RANDOM"; mkdir -p "$stub"; cp "$2"/*.sh "$stub/"
    printf 'echo "$*" >> "%s/calls"\n' "$stub" > "$stub/cloud-ship-hm-content-consent.sh"
    GATE_VM=$vm gate_of "$1" workflow_run > "$g"
    OPTIN_VMS= run_gate "$g" workflow_run "change [deploy-fleet]" "change [deploy-fleet]" "$stub"
    ck "$vm: the consent step runs with the vm" "$RC/$(tr '\n' ';' < "$stub/calls" 2>/dev/null)" "0/gate $vm 99;"
  done

  # every step after the gate that can act is gated on skip, so held = no deploy
  local loose
  loose=$(awk '/^  deploy:$/{d=1} /^  import:$/{d=0}
    d && /^        id: gate$/{a=1; next}
    a && d && /^      - (name|uses):/{ if (n!="" && !ok) print n; n=$0; ok=0 }
    a && d && /^        if: .*steps\.gate\.outputs\.(skip != .true.|held == .true.)/{ok=1}
    END{ if (n!="" && !ok) print n }' "$1")
  ck "every deploy-job step after the gate depends on its verdict" "$loose" ""
  ck "the held step carries the name the supersede range reads" \
     "$(grep -c '^      - name: Delivery held (consent gate)$' "$1")/$(grep -c '^HELD_STEP="Delivery held (consent gate)"$' "$2/cloud-ship-hm-supersede-range.sh")" "1/1"
}

echo "source"; suite "$WF_SRC" "$SCRIPTS"
echo "generated"; suite "$WF_GEN" "$REPO_ROOT/.github/workflows/scripts"

mutant() {  # $1 = label, $2 = file (wf|<script name>), $3 = sed expression
  local m="$TMP/m-$RANDOM$RANDOM" f0=$FAIL p0=$PASS f1
  mkdir -p "$m"; cp "$SCRIPTS"/*.sh "$m/"; cp "$WF_SRC" "$m/wf.yml"
  local t="$m/$2"; [ "$2" = wf ] && t="$m/wf.yml"
  cp "$t" "$t.orig"; sed -i "$3" "$t"
  if cmp -s "$t" "$t.orig"; then FAIL=$((FAIL+1)); echo "  FAIL mutant '$1' did not apply"; return; fi
  suite "$m/wf.yml" "$m" >/dev/null 2>&1; f1=$FAIL; FAIL=$f0; PASS=$p0
  if [ "$f1" -gt "$f0" ]; then PASS=$((PASS+1)); echo "  ok   mutant '$1' killed"
  else FAIL=$((FAIL+1)); echo "  FAIL mutant '$1' SURVIVED"; fi
}
mutant "held still deploys"        wf 's/echo "skip=true" >> "\$GITHUB_OUTPUT"$/echo "skip=false" >> "$GITHUB_OUTPUT"/'
mutant "held is reported red"      wf '/This run being green does \*\*not\*\* mean the VM was updated/{n;s/exit 0/exit 1/}'
mutant "held continues to deploy"  wf '/This run being green does \*\*not\*\* mean the VM was updated/{n;s/exit 0/return 0/}'
mutant "every failure is held"     wf 's/\[ "\$rc" -eq 10 \] || exit "\$rc"/true/'
mutant "content refusal passes"    cloud-ship-hm-content-consent.sh 's/1) exit 10 ;;/1) ;;/'
mutant "trigger refusal passes"    cloud-ship-b-infra-deploy-authorization.sh 's/^    exit 10$/    return 0/'
mutant "consent called without a vm" wf 's/^\( *\)CONSENT=\(.*\)$/\1CONSENT=\2\n\1bash "$CONSENT" pin/'
mutant "Ship step ignores verdict" wf "s/if: steps.gate.outputs.skip != 'true' \&\& steps.split.outputs.mode != 'on'/if: steps.split.outputs.mode != 'on'/"

echo "── $PASS passed, $FAIL failed ──"
[ "$FAIL" -eq 0 ] && echo PASS || { echo FAILED; exit 1; }
