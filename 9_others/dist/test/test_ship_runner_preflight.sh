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
  bash -c '. "$1"; _ship_free_mib() { printf "%s" "$F"; }; _ship_burst_store() { cat "$W/rec"; }; _ship_other_legs() { echo 0; }
           W="$4" F="$2" RUNNER_ENVIRONMENT="$3" SHIP_DISK_WAIT_S=0 ship_runner_preflight 12 >/dev/null' _ "$3" "$1" "$2" "$W"; }
t() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
rec 9 5000;  run 1000 self-hosted "$SRC"; t "9 jobs measured: a short disk only warns" $? 0
rec 10 5000; run 18312 self-hosted "$SRC"; t "10 jobs: floor 12288 + burst 5000 + 1024 = 18312 MiB starts" $? 0
rec 10 5000; run 18311 self-hosted "$SRC"; t "one MiB under is refused" $? 1
rec 10 3612; run 16924 self-hosted "$SRC"; t "the measured 3612 MiB gives 16924 MiB" $? 0
rec 10 3612; run 16923 self-hosted "$SRC"; t "16923 MiB is refused" $? 1
rec 10 100;  run 13411 self-hosted "$SRC"; t "a small measured burst is not rounded up" $? 1
rec 10 100;  run 13412 self-hosted "$SRC"; t "floor + 100 + 1024 starts" $? 0
sed 's/END { if (s >= k) m = sm; printf/END { if (s >= k) m = sm; m = int((m + 1023) \/ 1024) * 1024; printf/' "$SRC" > "$W/m"; rec 10 3612; run 16924 self-hosted "$W/m"; t "mutant (rounded to GiB) refuses 16924" $? 1
split() { : > "$W/rec"; echo "3612 x vm=oci-apps kind=ship" >> "$W/rec"; i=0; while [ "$i" -lt "$1" ]; do echo "1000 x vm=oci-apps run=1 kind=ship era=split" >> "$W/rec"; i=$((i + 1)); done; }
split 9;  run 16923 self-hosted "$SRC"; t "9 oci-apps jobs since the split: the old maximum holds" $? 1
split 10; run 14312 self-hosted "$SRC"; t "10 oci-apps jobs since the split: their maximum decides" $? 0
sed 's/if (s >= k) m = sm;/if (0) m = sm;/' "$SRC" > "$W/m"; split 10; run 14312 self-hosted "$W/m"; t "mutant (split maximum ignored) refuses" $? 1
# fail fast: nobody else shipping means no wait; another leg means wait
ff() { # $1 = other legs, $2 = script -> number of sleeps
  : > "$W/sleeps"; bash -c '. "$1"; W="$2"; O="$3"; _ship_free_mib() { echo 1; }; _ship_burst_store() { cat "$W/rec"; }; _ship_other_legs() { echo "$O"; }
    sleep() { echo s >> "$W/sleeps"; }; RUNNER_ENVIRONMENT=self-hosted SHIP_DISK_WAIT_S=3 SHIP_DISK_WAIT_STEP_S=1 ship_runner_preflight 12 >/dev/null' _ "$2" "$W" "$1"
  wc -l < "$W/sleeps" | tr -d ' '; }
rec 10 5000
t "no other leg: fails at once" "$(ff 0 "$SRC")" 0
t "another leg running: waits the bounded time" "$(ff 1 "$SRC")" 3
sed 's/\[ "\$(_ship_other_legs)" -gt 0 \] || break/:/' "$SRC" > "$W/m"; t "mutant (no fail-fast) waits with nobody there" "$(ff 0 "$W/m")" 3
rec 10 5000; run "" self-hosted "$SRC"; t "unreadable disk is refused once enforcing" $? 1
rec 10 5000; run 1 github-hosted "$SRC"; t "hosted leg is not touched" $? 0
sed 's/need=\$((floor \* 1024 + max + margin \* 1024))$/need=$((floor * 1024))/' "$SRC" > "$W/m"; rec 10 5000; run 18311 self-hosted "$W/m"; t "mutant (burst ignored) lets it through" $? 0

rec 9 5000; i=0; while [ $i -lt 5 ]; do echo "100 x kind=import" >> "$W/rec"; i=$((i + 1)); done
run 1000 self-hosted "$SRC"; t "import records do not count towards the 10 jobs" $? 0

# the temporary hosted fallback (config.json native.ship_hosted_fallback) empties the label of the listed VMs only
hosted() { # $1 = ship.yml -> label map after the fallback
  line="$(grep -F 'reduce $h[] as $v' "$1" | head -1 | sed "s/.*--argjson h \"\$HOSTED\" '//; s/' <<<.*//")"
  jq -c --argjson h "$(jq -c '.native.ship_hosted_fallback.vms // []' "$ROOT/config.json")" "$line" <<< '{"oci-apps":"L","oci-analytics":"L","oci-mail":"L"}'; }
t "oci-analytics is hosted, oci-apps and oci-mail keep their label" "$(hosted "$ROOT/1_cicd/src/cicd/ship.yml")" '{"oci-apps":"L","oci-analytics":"","oci-mail":"L"}'
t "oci-apps is never in the hosted fallback" "$(jq -r '.native.ship_hosted_fallback.vms // [] | index("oci-apps") // "no"' "$ROOT/config.json")" no
t "an import VM in the fallback is not split" "$(jq -r '.native.ship_hosted_fallback.vms // [] | .[]' "$ROOT/config.json" | while read -r v; do grep -E "^  HM_SPLIT_VMS:.*\b$v\b" "$ROOT/1_cicd/src/cicd/ship-home-manager.yml"; done | wc -l | tr -d ' ')" 0

# the job records before, lowest and after
bash -c '. "$1"; W="$2"; echo 20000 > "$W/free"; _ship_free_mib() { cat "$W/free"; }; _ship_burst_store() { [ "$1" = add ] && echo "$2" > "$W/added"; return 0; }
  RUNNER_ENVIRONMENT=self-hosted SHIP_BURST_EVERY_S=0.1; ship_burst_start; sleep 0.3; echo 15000 > "$W/free"; sleep 0.5
  echo 19000 > "$W/free"; ship_burst_stop >/dev/null' _ "$SRC" "$W"
t "the recorded burst is before minus lowest" "$(cut -d' ' -f1 "$W/added" 2>/dev/null)" 5000
grep -q 'ship_runner_preflight "' "$ROOT/1_cicd/src/cicd/ship.yml"; t "ship.yml calls the preflight" $? 0
grep -q 'trap ship_burst_stop EXIT' "$ROOT/1_cicd/src/cicd/ship.yml"; t "ship.yml records the burst on every exit" $? 0
exit $fail
