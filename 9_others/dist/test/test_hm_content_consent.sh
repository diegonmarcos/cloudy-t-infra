#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_hm_content_consent.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# test_hm_content_consent.sh — the Ship → home-manager gate decides consent on
# the CONTENT it would deploy, not on the trigger commit (#2025).
#
# Incident 2026-12-01 (run 46625577726, oci-apps job 142568937792): the
# upstream head was a gen-configs refresh whose diff held only the consolidated
# artifact ("input", no marker needed). The build shipped repo HEAD, so the
# earlier unmarked b_infra commit 3eea40f (wg0 spoke peers) reached oci-apps
# and blackholed it from oci-mail and oci-analytics for about 22 hours.
#
# Under test (cloud-ship-hm-content-consent.sh):
#   1. base: the revision live on the VM = the newest older run whose Ship step
#      succeeded for THAT VM; the recorded "hm-deployed-source" notice wins; a
#      push/dispatch run falls back to its head_sha; a workflow_run run without
#      the notice is never guessed; failed Ship / other VM / newer runs never count.
#   2. check: the incident shape (unmarked b_infra, then an input-only refresh)
#      is REFUSED and names the commit; the same commit WITH the marker ships;
#      another VM's own tree does not block this VM; a merge is judged by its
#      full range (side-branch commit and evil merge), not first parent.
#   3. gate: no deployed revision found -> refused (fail closed).
#   4. The real 2026-12-01 history (3eea40f^ .. 06ee323) is refused for oci-apps.
#   5. Workflow wiring (source and generated copy), generated script == source.
#   6. Mutations of the script are killed.
set -uo pipefail
REPO_ROOT="${GITHUB_WORKSPACE:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
SRC="$REPO_ROOT/1_cicd/src/scripts/cloud-ship-hm-content-consent.sh"
GEN="$REPO_ROOT/.github/workflows/scripts/cloud-ship-hm-content-consent.sh"
DIST="$REPO_ROOT/1_cicd/dist/scripts/cloud-ship-hm-content-consent.sh"
WF_SRC="$REPO_ROOT/1_cicd/src/cicd/ship-home-manager.yml"
WF_GEN="$REPO_ROOT/.github/workflows/ship-home-manager.yml"
command -v jq >/dev/null || { echo "::error::needs jq"; exit 1; }
export B_INFRA_DEPLOY_MARKER='[deploy-fleet]'
FAIL=0; PASS=0
ck() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "  ok   $1"; else FAIL=$((FAIL+1)); echo "  FAIL $1 (want '$3', got '$2')"; fi; }
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

echo "── home-manager content consent (#2025) ──"

fx() {  # $1 = fixtures dir, $2 = API path, stdin = JSON
  cat > "$1/$(printf '%s' "$2" | tr '/?=&' '____').json"
}
RUNS_PATH='actions/workflows/ship-home-manager.yml/runs?branch=main&per_page=100'

suite() {  # $1 = script under test
  S="$1"
  R="$TMP/repo-$RANDOM$RANDOM"; mkdir -p "$R" && cd "$R" || return
  git init -q -b main . && git config user.email t@t && git config user.name t
  mkdir -p 1_cloud-configs/dist b_infra/nixhm-sudo-oci-apps b_infra/nixhm-sudo-oci-mail b_infra/_shared
  echo '{}' > 1_cloud-configs/dist/_cloud-data-consolidated.json
  echo a > b_infra/nixhm-sudo-oci-apps/a.nix; echo m > b_infra/nixhm-sudo-oci-mail/m.nix
  git add -A && git commit -qm "c0 deployed"; C0=$(git rev-parse HEAD)

  # ── 2. incident shape: unmarked b_infra, then an input-only refresh ──
  git checkout -q -b incident
  echo peers > b_infra/nixhm-sudo-oci-apps/wg.nix; git add -A; git commit -qm "wireguard: spoke peers"; BAD=$(git rev-parse HEAD)
  echo '{"v":2}' > 1_cloud-configs/dist/_cloud-data-consolidated.json; git commit -qam "ci(gen-configs): refresh dist/ [skip ci]"
  OUT=$(bash "$S" check oci-apps "$C0" 2>&1); RC=$?
  ck "incident: unmarked b_infra + input-only refresh -> REFUSED" "$RC" "1"
  ck "incident: the refusal names the unconsented commit" "$(printf '%s' "$OUT" | grep -c "$BAD")" "1"
  ck "incident: HEAD^..HEAD alone shows input only (the old gate's view)" "$(git diff --name-only HEAD^ HEAD | grep -c '^b_infra/')" "0"
  bash "$S" check oci-mail "$C0" >/dev/null 2>&1; ck "another VM's own tree does not block oci-mail" "$?" "0"

  # same shape, marker present -> ships
  git checkout -q main; git checkout -q -b marked
  echo peers > b_infra/nixhm-sudo-oci-apps/wg.nix; git add -A; git commit -qm "wireguard: spoke peers [deploy-fleet]"
  echo '{"v":2}' > 1_cloud-configs/dist/_cloud-data-consolidated.json; git commit -qam "ci(gen-configs): refresh dist/ [skip ci]"
  bash "$S" check oci-apps "$C0" >/dev/null 2>&1; ck "marked b_infra + refresh -> ships" "$?" "0"
  # shared module, unmarked -> every VM refused
  echo s > b_infra/_shared/s.nix; git add -A; git commit -qm "shared module"
  bash "$S" check oci-mail "$C0" >/dev/null 2>&1; ck "unmarked b_infra/_shared blocks every VM" "$?" "1"

  # merge: side-branch unmarked commit, merge commit marked, first-parent = input only
  git checkout -q main; git checkout -q -b side
  echo side > b_infra/nixhm-sudo-oci-apps/side.nix; git add -A; git commit -qm "side: unmarked"; SIDE=$(git rev-parse HEAD)
  git checkout -q main; git checkout -q -b mergecase
  echo '{"v":3}' > 1_cloud-configs/dist/_cloud-data-consolidated.json; git commit -qam "refresh"
  git merge -q --no-ff -m "merge side [deploy-fleet]" side >/dev/null
  ck "merge: first-parent diff carries b_infra but the side commit is the unmarked one" "$(git diff --name-only HEAD^ HEAD | grep -c '^b_infra/')" "1"
  OUT=$(bash "$S" check oci-apps "$C0" 2>&1); RC=$?
  ck "merge: unmarked side-branch commit -> REFUSED" "$RC" "1"
  ck "merge: refusal names the side commit" "$(printf '%s' "$OUT" | grep -c "$SIDE")" "1"
  # evil merge: clean side, b_infra content introduced by the unmarked merge itself
  git checkout -q main; git checkout -q -b side2; echo r > README; git add -A; git commit -qm "side2 docs"
  git checkout -q main; git checkout -q -b evil
  git merge -q --no-ff --no-commit side2 >/dev/null 2>&1; echo evil > b_infra/nixhm-sudo-oci-apps/evil.nix; git add -A; git commit -qm "merge side2"
  bash "$S" check oci-apps "$C0" >/dev/null 2>&1; ck "evil merge adding b_infra without marker -> REFUSED" "$?" "1"
  git checkout -q main; git checkout -q -b clean
  echo r > README; git add -A; git commit -qm "docs only"
  bash "$S" check oci-apps "$C0" >/dev/null 2>&1; ck "nothing in b_infra since the deployed revision -> ships" "$?" "0"
  bash "$S" check oci-apps "$(git rev-parse incident)" >/dev/null 2>&1; ck "base not an ancestor of HEAD -> exit 3" "$?" "3"
  # a late run of an older head, the newer one already deployed (run 51745506152): held, not a failure
  git checkout -q "$C0"
  bash "$S" check oci-apps "$(git rev-parse clean)" >/dev/null 2>&1; ck "HEAD older than the deployed revision -> exit 4" "$?" "4"
  L="$TMP/l-$RANDOM$RANDOM"; mkdir -p "$L"
  fx "$L" "$RUNS_PATH" <<<"{\"workflow_runs\":[{\"id\":60,\"event\":\"push\",\"status\":\"completed\",\"conclusion\":\"success\",\"head_sha\":\"$(git rev-parse clean)\"}]}"
  fx "$L" "actions/runs/60/jobs?per_page=100" <<<'{"jobs":[{"id":600,"name":"oci-apps","steps":[{"name":"Ship","conclusion":"success"}]}]}'
  HM_CONSENT_FIXTURES=$L bash "$S" gate oci-apps 99 >/dev/null 2>&1; ck "gate: superseded run is HELD (exit 10), never deployed" "$?" "10"
  git checkout -q clean

  # ── 1. base selection ──
  F="$TMP/fx-$RANDOM$RANDOM"; mkdir -p "$F"
  fx "$F" "$RUNS_PATH" <<EOF
{"workflow_runs":[
 {"id":120,"event":"push","status":"completed","conclusion":"success","head_sha":"$(printf 'f%.0s' {1..40})"},
 {"id":95,"event":"push","status":"completed","conclusion":"failure","head_sha":"$(printf '9%.0s' {1..40})"},
 {"id":90,"event":"workflow_run","status":"completed","conclusion":"success","head_sha":"$(printf '8%.0s' {1..40})"},
 {"id":80,"event":"workflow_run","status":"completed","conclusion":"failure","head_sha":"$(printf '7%.0s' {1..40})"},
 {"id":70,"event":"push","status":"completed","conclusion":"failure","head_sha":"$(printf '6%.0s' {1..40})"},
 {"id":60,"event":"workflow_dispatch","status":"completed","conclusion":"success","head_sha":"$C0"}]}
EOF
  # 95: oci-apps Ship failed. 90: workflow_run, Ship ok, no record notice (pre-#2025).
  # 80: workflow_run, Ship ok for oci-mail only. 70: push, oci-apps Ship ok.
  # 60: dispatch, oci-apps Ship ok.
  fx "$F" "actions/runs/95/jobs?per_page=100" <<<'{"jobs":[{"id":950,"name":"oci-apps","steps":[{"name":"Ship","conclusion":"failure"}]}]}'
  fx "$F" "actions/runs/90/jobs?per_page=100" <<<'{"jobs":[{"id":900,"name":"oci-apps","steps":[{"name":"Ship","conclusion":"success"}]}]}'
  fx "$F" "actions/runs/80/jobs?per_page=100" <<<'{"jobs":[{"id":800,"name":"oci-mail","steps":[{"name":"Ship","conclusion":"success"}]},{"id":801,"name":"oci-apps","steps":[{"name":"Ship","conclusion":"skipped"}]}]}'
  fx "$F" "actions/runs/70/jobs?per_page=100" <<<'{"jobs":[{"id":700,"name":"oci-apps","steps":[{"name":"Ship","conclusion":"success"}]}]}'
  fx "$F" "actions/runs/60/jobs?per_page=100" <<<'{"jobs":[{"id":600,"name":"oci-apps","steps":[{"name":"Ship","conclusion":"success"}]}]}'
  fx "$F" "check-runs/800/annotations" <<<"[{\"message\":\"hm-deployed-source oci-mail $(printf 'a%.0s' {1..40})\"}]"
  ck "base: failed Ship, unrecorded workflow_run and other-VM runs skipped; push head_sha used" \
     "$(HM_CONSENT_FIXTURES=$F bash "$S" base oci-apps 100 2>/dev/null)" "$(printf '6%.0s' {1..40})"
  ck "base: newer runs never count" "$(HM_CONSENT_FIXTURES=$F bash "$S" base oci-apps 65 2>/dev/null)" "$C0"
  ck "base: recorded notice gives the VM's own revision" "$(HM_CONSENT_FIXTURES=$F bash "$S" base oci-mail 100 2>/dev/null)" "$(printf 'a%.0s' {1..40})"
  fx "$F" "check-runs/900/annotations" <<<"[{\"message\":\"hm-deployed-source oci-apps $(printf 'b%.0s' {1..40})\"},{\"message\":\"hm-deployed-source oci-mail $(printf 'c%.0s' {1..40})\"}]"
  ck "base: a recorded workflow_run deploy counts (its notice, not head_sha)" \
     "$(HM_CONSENT_FIXTURES=$F bash "$S" base oci-apps 100 2>/dev/null)" "$(printf 'b%.0s' {1..40})"

  # ── 3. gate end to end on the incident branch ──
  git checkout -q incident
  G="$TMP/g-$RANDOM$RANDOM"; mkdir -p "$G"
  fx "$G" "$RUNS_PATH" <<<"{\"workflow_runs\":[{\"id\":60,\"event\":\"workflow_dispatch\",\"status\":\"completed\",\"conclusion\":\"success\",\"head_sha\":\"$C0\"}]}"
  fx "$G" "actions/runs/60/jobs?per_page=100" <<<'{"jobs":[{"id":600,"name":"oci-apps","steps":[{"name":"Ship","conclusion":"success"}]}]}'
  HM_CONSENT_FIXTURES=$G bash "$S" gate oci-apps 99 >/dev/null 2>&1; ck "gate: 2026-12-01 shape REFUSED (held, exit 10)" "$?" "10"
  git checkout -q marked~1
  HM_CONSENT_FIXTURES=$G bash "$S" gate oci-apps 99 >/dev/null 2>&1; ck "gate: marked shape ships" "$?" "0"
  E="$TMP/e-$RANDOM$RANDOM"; mkdir -p "$E"; fx "$E" "$RUNS_PATH" <<<'{"workflow_runs":[]}'
  HM_CONSENT_FIXTURES=$E bash "$S" gate oci-apps 99 >/dev/null 2>&1; ck "gate: no deployed revision found -> REFUSED (fail closed)" "$?" "1"
  OUT=$(HM_CONSENT_FIXTURES=$E bash "$S" gate oci-apps 99 2>&1)
  ck "gate: an empty search is a named error" "$(printf '%s' "$OUT" | grep -c '::error::.*cannot be determined (NO-DEPLOY-RECORD)')" "1"

  # ── 3b. a quiet VM: its last Ship is past the first page of runs (run 51921905883) ──
  Q="$TMP/q-$RANDOM$RANDOM"; mkdir -p "$Q"
  fx "$Q" "$RUNS_PATH" <<<"$(jq -nc '{workflow_runs:[range(300;200;-1)|{id:.,event:"push",status:"completed",head_sha:("d"*40)}]}')"
  fx "$Q" "$RUNS_PATH&page=2" <<<"{\"workflow_runs\":[{\"id\":60,\"event\":\"push\",\"status\":\"completed\",\"head_sha\":\"$C0\"}]}"
  fx "$Q" "actions/runs/60/jobs?per_page=100" <<<'{"jobs":[{"id":600,"name":"oci-apps","steps":[{"name":"Ship","conclusion":"success"}]}]}'
  ck "base: a Ship 101 runs back is found (default window, second page)" \
     "$(HM_CONSENT_FIXTURES=$Q bash "$S" base oci-apps 999 2>/dev/null)" "$C0"
  ck "base: the search stops at HM_CONSENT_MAX_RUNS" \
     "$(HM_CONSENT_MAX_RUNS=100 HM_CONSENT_FIXTURES=$Q bash "$S" base oci-apps 999 2>/dev/null)" ""
  HM_CONSENT_MAX_RUNS=100 HM_CONSENT_FIXTURES=$Q bash "$S" gate oci-apps 999 >/dev/null 2>&1; ck "gate: a Ship beyond the limit -> REFUSED" "$?" "1"
  cd "$REPO_ROOT" || return
}

# ── the gated revision is the built revision (run 51942255155) ──
pin_suite() {  # $1 = consent script, $2 = orchestrator, $3 = workflow
  local S="$1" d="$TMP/pin-$RANDOM$RANDOM" base head pinned
  git init -q --bare -b main "$d.origin"; git clone -q "$d.origin" "$d.w" 2>/dev/null; cd "$d.w" || return
  git config user.email t@t; git config user.name t; git checkout -q -B main
  mkdir -p b_infra/nixhm-sudo-oci-apps; echo a > b_infra/nixhm-sudo-oci-apps/a.nix
  printf '#!/bin/sh\ngit rev-parse HEAD > "$BUILT"\n' > b_infra/nixhm-sudo-oci-apps/build.sh
  git add -A; git commit -qm c0; base=$(git rev-parse HEAD); git push -q origin main 2>/dev/null
  git clone -q "$d.origin" "$d.r"
  echo n > b_infra/nixhm-sudo-oci-apps/n.nix; git add -A; git commit -qm "unmarked, pushed after the trigger"; head=$(git rev-parse HEAD); git push -q origin main 2>/dev/null
  cd "$d.r" || return
  ck "pin: the stale checkout alone would pass (the hole)" "$(bash "$S" check oci-apps "$base" >/dev/null 2>&1; echo $?)" "0"
  sed -n '/^          if git remote get-url origin/,/^          SHIP_SHA=/s/^          //p' "$3" > "$d.pin"; echo 'echo "$SHIP_SHA"' >> "$d.pin"
  pinned=$(bash -e "$d.pin" 2>/dev/null)
  ck "pin: prints the tip of origin/main" "$pinned" "$head"
  ck "pin: the gate now refuses the unmarked commit" "$(bash "$S" check oci-apps "$base" >/dev/null 2>&1; echo $?)" "1"
  # a commit lands after the gate and the builder re-syncs: the build stays on the gated sha
  cd "$d.w" || return; echo l > late; git add -A; git commit -qm late; git push -q origin main 2>/dev/null
  cd "$d.r" || return; git fetch -q origin main; git checkout -q --detach FETCH_HEAD
  env -u GITHUB_WORKSPACE BUILT="$d.built" HM_SOURCE_SHA="$head" bash "$2" oci-apps >/dev/null 2>&1
  ck "pin: the orchestrator builds the gated revision, not the newer tip" "$(cat "$d.built" 2>/dev/null)" "$head"
  ck "pin: the gate pins before content consent, for every event" "$(grep -c '^          SHIP_SHA=$(git rev-parse HEAD)$' "$3")" "1"
  ck "pin: build and export containers receive the gated sha" "$(grep -c '^            -e HM_SOURCE_SHA \\$' "$3")" "2"
  ck "pin: build and export steps take it from the gate" "$(grep -c 'HM_SOURCE_SHA: ${{ steps.gate.outputs.sha }}' "$3")" "2"
  ck "pin: a build from another revision goes red" "$(grep -c '"$(git rev-parse HEAD)" = "${{ steps.gate.outputs.sha }}" ] ||' "$3")" "1"
  cd "$REPO_ROOT" || return
}
ORCH="$REPO_ROOT/1_cicd/src/scripts/cloud-ship-orchestrate-homemanager.sh"

suite "$SRC"
pin_suite "$SRC" "$ORCH" "$WF_SRC"

# ── 4. the real history: 3eea40f^ was live, 06ee323 (input-only refresh) was the build ──
INC_BAD=3eea40f2acb5b258e9cc991f5cc38b1c5cfebb24
INC_HEAD=06ee3237341bdaddbb77a7f3dc7dd08c68d0cbac
git -C "$REPO_ROOT" cat-file -e "$INC_HEAD^{commit}" 2>/dev/null && git -C "$REPO_ROOT" cat-file -e "$INC_BAD^^{commit}" 2>/dev/null \
  || git -C "$REPO_ROOT" fetch -q --no-tags origin "$INC_HEAD" --depth=20 2>/dev/null || true
if H="$TMP/hist" && git clone -q --no-checkout --shared "$REPO_ROOT" "$H" 2>/dev/null \
   && git -C "$H" -c advice.detachedHead=false checkout -q "$INC_HEAD" 2>/dev/null \
   && git -C "$H" cat-file -e "$INC_BAD^^{commit}" 2>/dev/null; then
  OUT=$(cd "$H" && bash "$SRC" check oci-apps "$INC_BAD^" 2>&1); RC=$?
  ck "real 2026-12-01: 3eea40f^..06ee323 for oci-apps -> REFUSED" "$RC" "1"
  ck "real 2026-12-01: refusal names 3eea40f" "$(printf '%s' "$OUT" | grep -c "content-consent: $INC_BAD touches b_infra/")" "1"
else
  echo "  note real-history case not reachable in this checkout (fixture repo above models it)"
fi

# ── 5. wiring ──
for wf in "$WF_SRC" "$WF_GEN"; do
  n=$(basename "$(dirname "$wf")")/$(basename "$wf")
  ck "$n: gate calls content-consent for push|workflow_run" "$(grep -c 'consent bash "$CONSENT" gate "$VM" "${{ github.run_id }}"' "$wf")" "1"
  ck "$n: content-consent sits in the push|workflow_run branch" "$(grep -B12 'bash "$CONSENT" gate' "$wf" | grep -c 'push|workflow_run)')" "1"
  ck "$n: Ship step has id ship" "$(grep -A1 -- '- name: Ship$' "$wf" | grep -c 'id: ship')" "1"
  ck "$n: deployed revision recorded after a successful Ship" "$(grep -c "steps.ship.outcome == 'success'" "$wf")" "1"
  ck "$n: record notice uses the tag the script reads" "$(grep -c 'echo "::notice::hm-deployed-source ${{ matrix.vm }} $(git rev-parse HEAD)"' "$wf")" "1"
done
ck "script tag == workflow tag" "$(grep -c '^RECORD_TAG="hm-deployed-source"$' "$SRC")" "1"
if [ -f "$WF_GEN" ]; then
  ck "generated workflow == banner + source" "$(tail -n +13 "$WF_GEN" | cmp -s - "$WF_SRC" && echo same)" "same"
fi
for g in "$GEN" "$DIST"; do
  ck "$(basename "$(dirname "$(dirname "$g")")")/…/$(basename "$g") == banner + source" "$(tail -n +15 "$g" 2>/dev/null | cmp -s - <(tail -n +2 "$SRC") && echo same)" "same"
done

# ── 6. mutation ──
M1="$TMP/m1.sh"; sed 's/grep -qF -- "\$marker"/true/' "$SRC" > "$M1"                          # marker ignored
M2="$TMP/m2.sh"; sed 's/git rev-list "\$base..HEAD"/git rev-list --first-parent "$base..HEAD"/' "$SRC" > "$M2"  # first-parent only
M3="$TMP/m3.sh"; sed 's/\*) continue ;;  # workflow_run/*) sha="$head" ;;  # workflow_run/' "$SRC" > "$M3"  # guesses head_sha
M4="$TMP/m4.sh"; sed '/cannot be determined/{n;s/exit 1/exit 0/}' "$SRC" > "$M4"                 # no base = open
M5="$TMP/m5.sh"; sed 's/diff-tree --cc/diff-tree --first-parent/' "$SRC" > "$M5"                 # merge by first parent
M6="$TMP/m6.sh"; sed 's/\.conclusion == "success"))\]/.conclusion != null))]/' "$SRC" > "$M6"   # failed Ship counts
M7="$TMP/m7.sh"; sed 's/4) exit 10 ;;/4) ;;/' "$SRC" > "$M7"                                      # superseded run deploys
M8="$TMP/m8.sh"; sed 's/HM_CONSENT_MAX_RUNS:-500/HM_CONSENT_MAX_RUNS:-60/' "$SRC" > "$M8"            # the old window
M9="$TMP/m9.sh"; sed 's/= 100 \] || break/= -1 ] || break/' "$SRC" > "$M9"                          # first page only
M10="$TMP/m10.sh"; sed 's/why=NO-DEPLOY-RECORD;/why=rc=0;/' "$SRC" > "$M10"                       # unnamed empty result
M11="$TMP/m11.sh"; sed 's/\[ "\$seen" -lt "\$MAX_RUNS" \] || break/:/' "$SRC" > "$M11"              # no search limit
for m in "$M1" "$M2" "$M3" "$M4" "$M5" "$M6" "$M7" "$M8" "$M9" "$M10" "$M11"; do
  if cmp -s "$m" "$SRC"; then FAIL=$((FAIL+1)); echo "  FAIL mutant $(basename "$m") did not apply"; continue; fi
  f0=$FAIL; p0=$PASS; suite "$m" >/dev/null 2>&1; f1=$FAIL; FAIL=$f0; PASS=$p0
  if [ "$f1" -gt "$f0" ]; then PASS=$((PASS+1)); echo "  ok   mutant $(basename "$m") killed"
  else FAIL=$((FAIL+1)); echo "  FAIL mutant $(basename "$m") SURVIVED"; fi
done

P1="$TMP/p1.yml"; sed 's/git checkout -q --detach FETCH_HEAD$/true/' "$WF_SRC" > "$P1"              # no pin in the gate
P2="$TMP/p2.sh"; sed 's/git checkout -q --detach "$HM_SOURCE_SHA"/true/' "$ORCH" > "$P2"              # build ignores the sha
P3="$TMP/p3.yml"; sed '/^            -e HM_SOURCE_SHA \\$/d' "$WF_SRC" > "$P3"                              # sha not passed in
P4="$TMP/p4.yml"; sed '/^          if git remote get-url origin/,/^          fi$/d' "$WF_SRC" > "$P4"          # pin block gone
for m in "p1:$SRC:$ORCH:$P1" "p2:$SRC:$P2:$WF_SRC" "p3:$SRC:$ORCH:$P3" "p4:$SRC:$ORCH:$P4"; do
  IFS=: read -r n ms mo mw <<<"$m"
  f0=$FAIL; p0=$PASS; pin_suite "$ms" "$mo" "$mw" >/dev/null 2>&1; f1=$FAIL; FAIL=$f0; PASS=$p0
  if [ "$f1" -gt "$f0" ]; then PASS=$((PASS+1)); echo "  ok   mutant $n killed"
  else FAIL=$((FAIL+1)); echo "  FAIL mutant $n SURVIVED"; fi
done

echo "── $PASS passed, $FAIL failed ──"
[ "$FAIL" -eq 0 ] && echo PASS || { echo FAILED; exit 1; }
