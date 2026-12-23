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

# #2249: a self-hosted leg warns until enough jobs are measured, then never starts below runtime reserve + max burst + margin.
# runtime reserve = 5% of (disk - OS), rounded up (owner rule: containers <= (disk - OS) x 95%). Disk here: 147719 MiB,
# OS 16 GiB -> reserve ceil(131335 x 5 / 100) = 6567 MiB; with the OS reserve undeclared, 5% of the disk = 7386 MiB.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; SRC="$ROOT/1_cicd/src/scripts/cloud-ship-disk-headroom.sh"; fail=0
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
rec() { : > "$W/rec"; i=0; while [ "$i" -lt "$1" ]; do echo "$2 x" >> "$W/rec"; i=$((i + 1)); done; }
run() { # $1 = free MiB ("" = unreadable), $2 = runner env, $3 = script, $4 = OS reserve GiB (default 16; "-" = undeclared)
  local os="${4:-16}"; [ "$os" = "-" ] && os=""
  bash -c '. "$1"; _ship_free_mib() { printf "%s" "$F"; }; _ship_total_mib() { printf "%s" "${T-147719}"; }; _ship_burst_store() { cat "$W/rec"; }; _ship_other_legs() { echo 0; }
           W="$4" F="$2" RUNNER_ENVIRONMENT="$3" SHIP_DISK_WAIT_S=0 ship_runner_preflight "$5" >/dev/null' _ "$3" "$1" "$2" "$W" "$os"; }
t() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
rec 9 5000;  run 1000 self-hosted "$SRC"; t "9 jobs measured: a short disk only warns" $? 0
rec 10 5000; run 12591 self-hosted "$SRC"; t "10 jobs: reserve 6567 + burst 5000 + 1024 = 12591 MiB starts" $? 0
rec 10 5000; run 12590 self-hosted "$SRC"; t "one MiB under is refused" $? 1
rec 10 3612; run 11203 self-hosted "$SRC"; t "the measured 3612 MiB gives 11203 MiB" $? 0
rec 10 3612; run 11202 self-hosted "$SRC"; t "11202 MiB is refused" $? 1
rec 10 100;  run 7690 self-hosted "$SRC"; t "a small measured burst is not rounded up" $? 1
rec 10 100;  run 7691 self-hosted "$SRC"; t "reserve + 100 + 1024 starts" $? 0
sed 's/END { if (s >= k) m = sm; printf/END { if (s >= k) m = sm; m = int((m + 1023) \/ 1024) * 1024; printf/' "$SRC" > "$W/m"; rec 10 3612; run 11203 self-hosted "$W/m"; t "mutant (rounded to GiB) refuses 11203" $? 1
split() { : > "$W/rec"; echo "3612 x vm=oci-apps kind=ship" >> "$W/rec"; i=0; while [ "$i" -lt "$1" ]; do echo "1000 x vm=oci-apps run=1 kind=ship era=split" >> "$W/rec"; i=$((i + 1)); done; }
split 9;  run 11202 self-hosted "$SRC"; t "9 oci-apps jobs since the split: the old maximum holds" $? 1
split 10; run 8591 self-hosted "$SRC"; t "10 oci-apps jobs since the split: their maximum decides" $? 0
sed 's/if (s >= k) m = sm;/if (0) m = sm;/' "$SRC" > "$W/m"; split 10; run 8591 self-hosted "$W/m"; t "mutant (split maximum ignored) refuses" $? 1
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
sed 's/^  need=\$((reserve + max + margin \* 1024))$/  need=$((reserve))/' "$SRC" > "$W/m"; rec 10 5000; run 12590 self-hosted "$W/m"; t "mutant (burst ignored) lets it through" $? 0
sed 's/^  need=\$((reserve + max + margin \* 1024))$/  need=$((reserve + max))/' "$SRC" > "$W/m"; rec 10 3612; run 11202 self-hosted "$W/m"; t "mutant (margin dropped) lets it through" $? 0
# the reserve is the owner rule: 5% of (disk - OS)
rec 10 3612; run 12021 self-hosted "$SRC" -; t "OS reserve undeclared: 5% of the whole disk (7386 + 3612 + 1024 = 12022) refuses 12021" $? 1
rec 10 3612; run 12022 self-hosted "$SRC" -; t "OS reserve undeclared: 12022 starts" $? 0
sed 's/^  case "\$os" in .*) os=0 ;; esac$/  os=0/' "$SRC" > "$W/m"; rec 10 3612; run 11203 self-hosted "$W/m"; t "mutant (OS reserve ignored) refuses 11203" $? 1
sed 's|echo \$(( (base \* 5 + 99) / 100 ))|echo 12288|' "$SRC" > "$W/m"; rec 10 3612; run 11203 self-hosted "$W/m"; t "mutant (12 GiB min_free_gb as the reserve) refuses 11203" $? 1
T="" ; export T; rec 10 3612; run 99999 self-hosted "$SRC"; t "disk size unreadable is refused once enforcing" $? 1; unset T
for y in ship.yml ship-home-manager.yml; do
  grep -q 'ship_runner_preflight "${SHIP_OS_RESERVE_GB:-}"' "$ROOT/1_cicd/src/cicd/$y"; t "$y passes the OS reserve to the preflight" $? 0
  grep -q 'ship_runner_preflight .*min_free_gb' "$ROOT/1_cicd/src/cicd/$y"; t "$y does not reuse min_free_gb as the runtime reserve" $? 1
done
# the full-ship guard keeps the per-VM 12 GiB (the space a FULL ship needs)
t "min_free_gb of oci-apps stays 12" "$(jq -r '.vms["oci-A1-f_0"].gha.min_free_gb' "$ROOT/config.json")" 12
t "a full ship (8 services) still gets the 12 GiB floor" "$(bash -c '. "$1"; ship_effective_floor 8 12' _ "$SRC")" 12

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
breach() { # $1 = script, $2 = reserve MiB -> "<breach lines recorded>|<error lines printed>"
  bash -c '. "$1"; W="$2"; echo 20000 > "$W/free"; : > "$W/added"; _ship_free_mib() { cat "$W/free"; }; _ship_burst_store() { [ "$1" = add ] && echo "$2" > "$W/added"; return 0; }
    RUNNER_ENVIRONMENT=self-hosted SHIP_BURST_EVERY_S=0.1; ship_burst_start; SHIP_RESERVE_MIB="$3"; sleep 0.3; echo 15000 > "$W/free"; sleep 0.5
    echo 19000 > "$W/free"; ship_burst_stop > "$W/out"' _ "$1" "$W" "$2"
  printf '%s|%s' "$(grep -c ' breach=1' "$W/added")" "$(grep -c '::error::runner disk: free went down' "$W/out")"; }
t "a leg that went under the reserve is an error and recorded as a breach" "$(breach "$SRC" 16000)" "1|1"
t "a leg that stayed above the reserve is not a breach" "$(breach "$SRC" 6567)" "0|0"
sed 's/if \[ "\$low" -lt "\$SHIP_RESERVE_MIB" \]; then/if false; then/' "$SRC" > "$W/m"; t "mutant (lowest under the reserve not flagged) misses it" "$(breach "$W/m" 16000)" "0|0"
grep -q 'ship_runner_preflight "' "$ROOT/1_cicd/src/cicd/ship.yml"; t "ship.yml calls the preflight" $? 0
grep -q 'trap ship_burst_stop EXIT' "$ROOT/1_cicd/src/cicd/ship.yml"; t "ship.yml records the burst on every exit" $? 0
exit $fail
