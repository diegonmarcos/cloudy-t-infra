#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_ship_window.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2343 the declared ship window: the REAL step file posts start/end markers to the declared URL, the REAL engine opens one before
# every container replacement and closes it after the gate or on failure. ssh is a stub that records; no network.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
S="$ROOT/1_cicd/src/scripts"
STEP="$S/cloud-ship-container-step-ship-window.sh"
ENGINE="$S/cloud-ship-container-engine.sh"
FAILS=0
ok() { printf 'ok     %s\n' "$1"; }
bad() { printf 'FAIL   %s\n' "$1"; FAILS=$((FAILS + 1)); }
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT

drive() {   # <step file> <script> : run the script with the step sourced and ssh recorded
    : > "$W/log"
    ( STEPS_DIR="$S"; SERVICE_DIR="/x/user-comm_chat-mattermost"; DEPLOY_HOST=vm1; SSH_OPTS=""
      log_warn() { echo "WARN $*" >> "$W/log"; }
      ssh() { echo "ssh $*" >> "$W/log"; return "${SSH_RC:-0}"; }
      . "$1"; eval "$2" )
}
posts() { grep -o 'ship-window-[a-z]*","success":[a-z]*' "$W/log" | tr '\n' ' ' | sed 's/"//g; s/ $//'; }

drive "$STEP" 'ship_window_open; ship_window_close true'
[ "$(posts)" = "ship-window-start,success:true ship-window-end,success:true" ] && ok "a ship posts start then end" || bad "markers: $(cat "$W/log")"
grep -q '"service":"user-comm_chat-mattermost"' "$W/log" && grep -qF "$(jq -r .url "$ROOT/1_cicd/src/ship-window.json")" "$W/log" && ok "the service directory is named and the declared URL dialled from the deploy host" || bad "payload: $(cat "$W/log")"
drive "$STEP" 'ship_window_close false'
[ -z "$(posts)" ] && ok "no end marker without an open window" || bad "stray end marker"
drive "$STEP" 'ship_window_open; ship_window_close false; ship_window_close true'
[ "$(posts)" = "ship-window-start,success:true ship-window-end,success:false" ] && ok "a failed ship closes once, as failed" || bad "markers: $(posts)"
SSH_RC=255 drive "$STEP" 'set -e; ship_window_open; echo survived >> "$W/log"'
grep -q survived "$W/log" && grep -q '^WARN ship window' "$W/log" && ok "an unwritable marker only warns" || bad "a lost marker broke the ship: $(cat "$W/log")"

wired() {   # <engine file>: every armed cutover opens a window; the ship, redeploy and rollout arms close it once up; the exit handler closes the rest
    awk '!/^[[:space:]]*#/' "$1" > "$W/e"
    armed="$(grep -o 'CUTOVER_ARMED=1' "$W/e" | wc -l)"; opened="$(grep -o 'ship_window_open' "$W/e" | wc -l)"
    [ "$armed" -ge 5 ] && [ "$opened" = "$armed" ] \
        && [ "$(grep -c 'step_health; ship_window_close true; step_cutover_gate' "$W/e")" = 2 ] \
        && awk '/^        step_cutover_gate$/{g=NR} g && NR==g+1 && /ship_window_close true/{f=1} END{exit !f}' "$W/e" \
        && sed -n '/^_engine_on_exit()/,/^}/p' "$1" | grep -q 'ship_window_close "\$(' \
        && grep -q '^    cloud-ship-container-step-ship-window.sh' "$1"
}
wired "$ENGINE" && ok "the engine opens a window at every replacement and closes it once the service is up, or on exit" || bad "engine wiring"
sed 's/ship_window_close "\$(/true "$(/' "$ENGINE" > "$W/m1"; wired "$W/m1" && bad "mutant: no close on failure not caught" || ok "mutant: a failed ship that leaves its window open is red"
sed '0,/ship_window_open; /s///' "$ENGINE" > "$W/m2"; wired "$W/m2" && bad "mutant: a replacement without a window not caught" || ok "mutant: a replacement without a window is red"
sed 's/^        ship_window_close true$//' "$ENGINE" > "$W/m3"; wired "$W/m3" && bad "mutant: the ship arm never closing not caught" || ok "mutant: a ship arm that never closes its window is red"

[ "$FAILS" -eq 0 ] && { echo "== test_ship_window: held =="; exit 0; }
echo "== test_ship_window: $FAILS failed =="; exit 1
