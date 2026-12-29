#!/bin/bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_ship_deploy_coalesce.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2144 / #2304 newest wins: a "Deploy -> <vm>" job drops only the services a NEWER Ship run has already deployed.
#
# Incidents: ~25 Ship runs queued behind one lock replayed stale trees and an older build landed over a newer compose
# (2026-12-16). The first fix also skipped what a newer run had only built and queued, so under a steady stream of Ships
# a service was passed from run to run: #1979 went live 2h50m after its push, #1883 3h45m after (hickory, maddy).
# This tester EXECUTES the script against API fixtures (its seams) and proves each rule by mutation: a copy of the
# script with the rule removed must make this tester fail.
#
# A newer run covers a service only when ALL hold: higher run id, not failed/cancelled/skipped as a whole, its
# "Deploy -> <vm>" job completed with success, and its DEPLOY trace lists the service with status ok.
set -u
ROOT="${GITHUB_WORKSPACE:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
SCRIPT="${COALESCE_SCRIPT:-$ROOT/1_cicd/src/scripts/cloud-ship-deploy-coalesce.sh}"
command -v jq >/dev/null || { echo "::error::needs jq"; exit 1; }
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT

pass=0; fail=0
ck() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "  ok   $1"; else fail=$((fail+1)); echo "  FAIL $1 (want '$3', got '$2')"; fi; }

# --- fixture world -----------------------------------------------------------------------------------------
# runs: id:conclusion ("" = still running). Per run N: $W/jobs.N (jobs JSON), $W/trace.N.<vm> (trace JSON).
mkruns() { # id:conclusion ...
  local items="" r
  for r in "$@"; do items="$items{\"id\":${r%%:*},\"conclusion\":$( [ -n "${r#*:}" ] && printf '"%s"' "${r#*:}" || printf null ),\"head_branch\":\"main\"},"; done
  printf '{"workflow_runs":[%s]}' "${items%,}" > "$W/runs.json"
}
mkjobs() { # run build_status:build_concl deploy_status:deploy_concl [vm]
  local vm="${4:-oci-apps}"
  printf '{"jobs":[{"name":"Build → %s","status":"%s","conclusion":%s},{"name":"Deploy → %s","status":"%s","conclusion":%s}]}' \
    "$vm" "${2%%:*}" "$( [ -n "${2#*:}" ] && printf '"%s"' "${2#*:}" || printf null )" \
    "$vm" "${3%%:*}" "$( [ -n "${3#*:}" ] && printf '"%s"' "${3#*:}" || printf null )" > "$W/jobs.$1"
}
mktrace() { # run vm dir:status ...
  local run="$1" vm="$2"; shift 2; local items="" d
  for d in "$@"; do items="$items{\"dir\":\"${d%%:*}\",\"status\":\"${d#*:}\"},"; done
  printf '{"services":[%s]}' "${items%,}" > "$W/trace.$run.$vm"
}
cat > "$W/cmd-runs.sh" <<'SH'
#!/bin/sh
cat "$FIX/runs.json"
SH
cat > "$W/cmd-jobs.sh" <<'SH'
#!/bin/sh
cat "$FIX/jobs.$1" 2>/dev/null
SH
cat > "$W/cmd-trace.sh" <<'SH'
#!/bin/sh
cat "$FIX/trace.$1.$2" 2>/dev/null
SH
chmod +x "$W"/cmd-*.sh

reset() { rm -f "$W"/jobs.* "$W"/trace.* "$W"/runs.json "$W/out"; }
# run <script> <run_id> <vm> "<dirs>" -> prints "go=<..> dirs=<..>"
run() {
  : > "$W/out"
  FIX="$W" GITHUB_OUTPUT="$W/out" COALESCE_RUNS_CMD="$W/cmd-runs.sh" COALESCE_JOBS_CMD="$W/cmd-jobs.sh" COALESCE_TRACE_CMD="$W/cmd-trace.sh" \
    GH_REPO=o/r RUN_ID="$2" VM="$3" DIRS="$4" bash "$1" >"$W/log" 2>&1
  echo "go=$(sed -n 's/^go=//p' "$W/out") dirs=$(sed -n 's/^dirs=//p' "$W/out") skipped=$(sed -n 's/^skipped=//p' "$W/out")"
}

scenarios() { # <script> -> prints one verdict line per scenario
  local S="$1"
  # 1 newest run: nothing newer -> deploys everything
  reset; mkruns 100:; echo "newest-deploys-all  $(run "$S" 100 oci-apps 'a b')"
  # 2 a newer run already deployed both -> older skips everything
  reset; mkruns 100: 200:; mkjobs 200 completed:success completed:success; mktrace 200 oci-apps a:ok b:ok
  echo "newer-deploy-done  $(run "$S" 100 oci-apps 'a b')"
  # 3 newer run deployed only one (the other skipped as unchanged/superseded) -> keeps the other
  reset; mkruns 100: 200:; mkjobs 200 completed:success completed:success; mktrace 200 oci-apps a:ok b:skip
  echo "newer-covers-one  $(run "$S" 100 oci-apps 'a b')"
  # 4 newer run built them and its deploy is queued -> keeps: a promise is not a deploy
  reset; mkruns 100: 200:; mkjobs 200 completed:success pending:; mktrace 200 oci-apps a:ok b:ok
  echo "newer-deploy-pending  $(run "$S" 100 oci-apps 'a b')"
  # 5 newer run's deploy is running -> keeps
  reset; mkruns 100: 200:; mkjobs 200 completed:success in_progress:; mktrace 200 oci-apps a:ok b:ok
  echo "newer-deploy-running  $(run "$S" 100 oci-apps 'a b')"
  # 6 newer run's deploy failed -> keeps everything
  reset; mkruns 100: 200:; mkjobs 200 completed:success completed:failure; mktrace 200 oci-apps a:ok b:ok
  echo "newer-deploy-failed  $(run "$S" 100 oci-apps 'a b')"
  # 7 only an OLDER run deployed it -> keeps (an older run never covers)
  reset; mkruns 50: 100:; mkjobs 50 completed:success completed:success; mktrace 50 oci-apps a:ok b:ok
  echo "older-never-covers  $(run "$S" 100 oci-apps 'a b')"
  # 8 newer run is for another VM -> keeps
  reset; mkruns 100: 200:; mkjobs 200 completed:success completed:success oci-mail; mktrace 200 oci-mail a:ok b:ok
  echo "other-vm-keeps  $(run "$S" 100 oci-apps 'a b')"
  # 9 newer run cancelled as a whole -> keeps
  reset; mkruns 100: 200:cancelled; mkjobs 200 completed:success completed:success; mktrace 200 oci-apps a:ok b:ok
  echo "newer-cancelled  $(run "$S" 100 oci-apps 'a b')"
  # 10 newer deploy green but no readable deploy trace (it dropped everything) -> keeps
  reset; mkruns 100: 200:; mkjobs 200 completed:success completed:success
  echo "no-trace-keeps  $(run "$S" 100 oci-apps 'a b')"
  # 11 API unreadable -> keeps everything, never a silent skip
  reset; echo 'not json' > "$W/runs.json"; echo "api-down-keeps  $(run "$S" 100 oci-apps 'a b')"
  # 12 opt-out
  reset; mkruns 100: 200:; mkjobs 200 completed:success completed:success; mktrace 200 oci-apps a:ok b:ok
  echo "optout  $(SHIP_NO_COALESCE=true run "$S" 100 oci-apps 'a b')"
  # 13 newer run's deploy was skipped -> keeps
  reset; mkruns 100: 200:; mkjobs 200 completed:success completed:skipped; mktrace 200 oci-apps a:ok b:ok
  echo "newer-deploy-skipped  $(run "$S" 100 oci-apps 'a b')"
  # 14 the job names follow the VM (a newer oci-mail deploy covers an oci-mail job)
  reset; mkruns 100: 200:; mkjobs 200 completed:success completed:success oci-mail; mktrace 200 oci-mail a:ok b:ok
  echo "other-vm-covers  $(run "$S" 100 oci-mail 'a b')"
  # 15 steady stream (#1979/#1883): every turn of the lane finds a newer run already built and queued behind it.
  # The first run that holds the lane must still deploy the service.
  local turn shipped=""
  for turn in 100 200 300 400; do
    reset; mkruns $turn: $((turn+100)):; mkjobs $((turn+100)) completed:success queued:; mktrace $((turn+100)) oci-apps a:ok
    case "$(run "$S" $turn oci-apps a)" in "go=true dirs=a "*) shipped="$shipped $turn" ;; esac
  done
  echo "steady-stream  turns-that-deploy=$shipped"
}

check() { # <script> <label-prefix> <expect-file-lines> ; echo failures
  local S="$1" line name want got
  scenarios "$S" > "$W/got.txt"
  while IFS= read -r want; do
    name="${want%%  *}"; want="${want#*  }"
    got="$(grep "^$name  " "$W/got.txt" | sed 's/^[^ ]*  //')"
    ck "$2$name" "$got" "$want"
  done <<'EXP'
newest-deploys-all  go=true dirs=a b skipped=
newer-deploy-done  go=false dirs= skipped=a b
newer-covers-one  go=true dirs=b skipped=a
newer-deploy-pending  go=true dirs=a b skipped=
newer-deploy-running  go=true dirs=a b skipped=
newer-deploy-failed  go=true dirs=a b skipped=
older-never-covers  go=true dirs=a b skipped=
other-vm-keeps  go=true dirs=a b skipped=
newer-cancelled  go=true dirs=a b skipped=
no-trace-keeps  go=true dirs=a b skipped=
api-down-keeps  go=true dirs=a b skipped=
optout  go=true dirs=a b skipped=
newer-deploy-skipped  go=true dirs=a b skipped=
other-vm-covers  go=false dirs= skipped=a b
steady-stream  turns-that-deploy= 100 200 300 400
EXP
}

echo "── the script as shipped"
check "$SCRIPT" ""

# --- mutation: every rule removed must make the tester fail -----------------------------------------------------
echo "── mutants (each must be killed)"
mutate() { # <name> <sed-expr>
  local m="$W/mut.sh"; cp "$SCRIPT" "$m"; sed -i -E "$2" "$m"
  if cmp -s "$SCRIPT" "$m"; then fail=$((fail+1)); echo "  FAIL mutant $1: sed changed nothing (anchor drifted)"; return; fi
  scenarios "$m" > "$W/mut.got"
  scenarios "$SCRIPT" > "$W/base.got"
  if diff -q "$W/base.got" "$W/mut.got" >/dev/null; then fail=$((fail+1)); echo "  FAIL mutant $1 SURVIVED"
  else pass=$((pass+1)); echo "  ok   mutant $1 killed"; fi
}
mutate no-id-order        's/select\(\.id > \$me\)/select(.id != $me)/'
mutate no-conclusion-filter 's/\(\$c != "cancelled" and \$c != "failure" and \$c != "skipped" and \$c != "timed_out" and \$c != "startup_failure"\)/true/'
mutate no-deploy-check    's/\[ "\$\{DEPLOY_OK:-0\}" -lt 1 \]/false/'
mutate promise-covers     's/select\(\.status == "completed" and \.conclusion == "success"\)/select(.status != "completed" or .conclusion == "success")/'
mutate deploy-failed-ok   's/select\(\.status == "completed" and \.conclusion == "success"\)/select(.status == "completed")/'
mutate trace-status-ignored 's/select\(\.status == "ok"\) \| \.dir/.dir/'
mutate no-optout          's/\[ "\$\{SHIP_NO_COALESCE:-\}" = "true" \]/false/'
mutate api-down-skips     's/finish "\$DIRS" ""$/finish "" "$DIRS"/'
mutate wrong-vm-job       's/"Deploy → \$VM"/"Deploy → oci-apps"/'

echo ""
echo "  passed $pass, failed $fail"
[ "$fail" -eq 0 ]
