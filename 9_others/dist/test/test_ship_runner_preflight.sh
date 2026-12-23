#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_ship_runner_preflight.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2249: a self-hosted leg warns until enough jobs are measured, then never starts below floor + max burst + margin.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; SRC="$ROOT/1_cicd/src/scripts/cloud-ship-disk-headroom.sh"; fail=0
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
rec() { : > "$W/rec"; i=0; while [ "$i" -lt "$1" ]; do echo "$2 x" >> "$W/rec"; i=$((i + 1)); done; }
run() { # $1 = free MiB ("" = unreadable), $2 = runner env, $3 = script
  bash -c '. "$1"; _ship_free_mib() { printf "%s" "$F"; }; _ship_burst_store() { cat "$W/rec"; }
           W="$4" F="$2" RUNNER_ENVIRONMENT="$3" SHIP_DISK_WAIT_S=0 ship_runner_preflight 12 >/dev/null' _ "$3" "$1" "$2" "$W"; }
t() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
rec 9 5000;  run 1000 self-hosted "$SRC"; t "9 jobs measured: a short disk only warns" $? 0
rec 10 5000; run 18432 self-hosted "$SRC"; t "10 jobs, 18 GiB = floor 12 + burst 5 + 1 starts" $? 0
rec 10 5000; run 18431 self-hosted "$SRC"; t "10 jobs, just under is refused" $? 1
rec 10 100;  run 14000 self-hosted "$SRC"; t "small measured burst: floor + 1 + 1 applies" $? 1
rec 10 5000; run "" self-hosted "$SRC"; t "unreadable disk is refused once enforcing" $? 1
rec 10 5000; run 1 github-hosted "$SRC"; t "hosted leg is not touched" $? 0
sed 's/need=\$((floor + max + margin))$/need=$floor/' "$SRC" > "$W/m"; rec 10 5000; run 18431 self-hosted "$W/m"; t "mutant (burst ignored) lets it through" $? 0

rec 9 5000; i=0; while [ $i -lt 5 ]; do echo "100 x kind=import" >> "$W/rec"; i=$((i + 1)); done
run 1000 self-hosted "$SRC"; t "import records do not count towards the 10 jobs" $? 0

# the job records before, lowest and after
bash -c '. "$1"; W="$2"; echo 20000 > "$W/free"; _ship_free_mib() { cat "$W/free"; }; _ship_burst_store() { echo "$2" > "$W/added"; }
  RUNNER_ENVIRONMENT=self-hosted SHIP_BURST_EVERY_S=0.1; ship_burst_start; sleep 0.3; echo 15000 > "$W/free"; sleep 0.5
  echo 19000 > "$W/free"; ship_burst_stop >/dev/null' _ "$SRC" "$W"
t "the recorded burst is before minus lowest" "$(cut -d' ' -f1 "$W/added" 2>/dev/null)" 5000
grep -q 'ship_runner_preflight "' "$ROOT/1_cicd/src/cicd/ship.yml"; t "ship.yml calls the preflight" $? 0
grep -q 'trap ship_burst_stop EXIT' "$ROOT/1_cicd/src/cicd/ship.yml"; t "ship.yml records the burst on every exit" $? 0
exit $fail
