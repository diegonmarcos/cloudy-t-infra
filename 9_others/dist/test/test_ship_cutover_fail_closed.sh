#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_ship_cutover_fail_closed.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# test_ship_cutover_fail_closed.sh — a container cutover fails CLOSED (#1873).
#
# THE INCIDENT. 2026-12-09 08:19Z (Ship 48255805954): a relay cutover evicted
# the live c3bot-relay from 10.0.0.6:3119 with `docker rm -f`; the new holder
# did not end up serving the port and nothing listened there for ~35 minutes.
# The old container was deleted, so recovery needed a revert and a new Ship.
#
# THE CONTRACT. An evicted container is PARKED (restart policy off, stopped,
# renamed <name>.ship-parked, ledger .ship-parked). It is deleted only when the
# new container owns the real bound port and passes the declared probe
# (step_cutover_gate). Any failure while the engine is armed restores it
# through the engine's EXIT handler (cutover_restore) and the ship is red.
#
# Runs the REAL text: ship_park_lib + evict_socket_pre/_run + ship_park_gate
# from cloud-ship-container-step-deploy-compose.sh, the verify/restore/commit
# payloads and step_cutover_gate/cutover_restore from
# cloud-ship-container-step-deploy-cutover.sh, and _engine_on_exit lifted from
# cloud-ship-container-engine.sh, against a stateful stub docker/ss/curl. No
# daemon, no VM.
#
# Scenarios (the three the ticket names, plus guards):
#   A. new fails to start   -> red; old container restored, running, on :3119, own name + policy
#   B. new is unhealthy     -> red; new removed, old restored on :3119
#   B2. new up but bound on the wrong port (not the real one) -> red, old restored
#   C. real takeover        -> green; new owns :3119, parked container deleted, ledger gone
#   D. a redeploy that displaces nothing never runs restore and never touches containers
#   E. a deploy-declared cutover_probe (parity tester) that fails -> red, old restored
# Mutations (each must turn one scenario red, proving the case bites):
#   M1 EXIT handler without the restore            -> A fails
#   M2 gate without the probe (port-only)          -> B fails
#   M3 gate without the port-ownership check       -> B2 fails
#   M4 eviction back to `docker rm -f`             -> A fails (nothing to restore)
#   M5 commit that keeps the parked container      -> C fails
#   M6 park without `docker update --restart=no`   -> parked keeps restart=always (daemon restart would revive it)
#   M7 gate ignoring deploy.cutover_probe          -> E fails
set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(_d="$SCRIPT_DIR"; while [ "$_d" != "/" ] && [ ! -e "$_d/.git" ]; do _d="$(dirname "$_d")"; done; printf '%s' "$_d")"
S="$REPO_ROOT/1_cicd/src/scripts"
COMPOSE_STEP="$S/cloud-ship-container-step-deploy-compose.sh"
CUT_STEP="$S/cloud-ship-container-step-deploy-cutover.sh"
ENGINE="$S/cloud-ship-container-engine.sh"
for f in "$COMPOSE_STEP" "$CUT_STEP" "$ENGINE"; do [ -f "$f" ] || { echo "FAIL: $f missing"; exit 1; }; done
command -v jq >/dev/null || { echo "FAIL: jq required"; exit 1; }

pass=0; fail=0
ck() {
  if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "  ok   $1"
  else fail=$((fail+1)); echo "  FAIL $1: expected '$3', got '$2'"; fi
}

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
BIN="$WORK/bin"; mkdir -p "$BIN"
FIX="$WORK/fix"

# ── Stateful stubs ────────────────────────────────────────────────────────
# A container is $FIX/c/<n>/{name,policy,running,addr,port,project}; pid = n, its
# cgroup names the 64-hex id. ss lists running containers that have a port.
cat > "$BIN/docker" <<'STUB'
#!/bin/bash
F="$CUTOVER_FIX"
resolve() { for d in "$F"/c/*/; do [ -d "$d" ] || continue; n=$(basename "$d"); [ "$(cat "$d/name")" = "$1" ] || [ "$(cat "$d/cid")" = "$1" ] && { echo "$n"; return 0; }; done; return 1; }
echo "docker $*" >> "$F/calls"
case "$1" in
  inspect)
    shift; fmt=""; [ "$1" = --format ] && { fmt=$2; shift 2; }
    n=$(resolve "$1") || exit 1; d="$F/c/$n"
    case "$fmt" in
      *RestartPolicy*) cat "$d/policy" ;;
      *State.Running*) cat "$d/running" ;;
      *) echo "/$(cat "$d/name")" ;;
    esac ;;
  update) p=${2#--restart=}; n=$(resolve "$3") || exit 1; echo "$p" > "$F/c/$n/policy" ;;
  stop)   shift; [ "$1" = -t ] && shift 2; n=$(resolve "$1") || exit 1; echo false > "$F/c/$n/running" ;;
  start)  n=$(resolve "$2") || exit 1; [ -f "$F/start_fails.$(cat "$F/c/$n/name")" ] && exit 1; echo true > "$F/c/$n/running" ;;
  rename) n=$(resolve "$2") || exit 1; resolve "$3" >/dev/null && exit 1; [ -f "$F/rename_fails" ] && exit 1; echo "$3" > "$F/c/$n/name" ;;
  rm)     shift; while [ "${1:-}" = -f ]; do shift; done; n=$(resolve "$1") || exit 1; rm -rf "${F:?}/c/$n" ;;
  ps)     for d in "$F"/c/*/; do [ -d "$d" ] || continue; [ "$(cat "$d/running")" = true ] && echo "$(cat "$d/name") "; done ;;
  compose)
    case " $* " in
      *" down "*) for d in "$F"/c/*/; do [ -d "$d" ] || continue; [ "$(cat "$d/project")" = new ] && rm -rf "$d"; done ;;
      *" up "*)
        [ -f "$F/up_fails" ] && { echo "Error: container exited (1) during start" >&2; exit 1; }
        "$F/mk" "$(cat "$F/new_name")" "$(cat "$F/new_addr")" "$(cat "$F/new_port")" new unless-stopped ;;
    esac ;;
esac
exit 0
STUB
cat > "$BIN/sudo" <<'STUB'
#!/bin/bash
F="$CUTOVER_FIX"
if [ "$1" = ss ]; then
  eval "flt=\${$#}"; port=${flt##*:}
  for d in "$F"/c/*/; do [ -d "$d" ] || continue
    [ "$(cat "$d/running")" = true ] && [ "$(cat "$d/port")" = "$port" ] \
      && printf 'LISTEN 0 511 %s:%s 0.0.0.0:* users:(("app",pid=%s,fd=6))\n' "$(cat "$d/addr")" "$port" "$(basename "$d")"
  done; exit 0
fi
cmd=$1; shift
set -- $(for a in "$@"; do case "$a" in /proc/*) printf '%s\n' "$F$a" ;; *) printf '%s\n' "$a" ;; esac; done)
exec "$cmd" "$@"
STUB
# curl: 2xx only when the fixture says the new service is healthy
cat > "$BIN/curl" <<'STUB'
#!/bin/bash
echo "curl $*" >> "$CUTOVER_FIX/calls"
[ -f "$CUTOVER_FIX/healthy" ]
STUB
cat > "$BIN/sleep" <<'STUB'
#!/bin/sh
exit 0
STUB
chmod +x "$BIN"/*
PATH="$BIN:$PATH"; export PATH

reset() {
  rm -rf "$FIX"; mkdir -p "$FIX/c" "$FIX/proc" "$FIX/deploy"; : > "$FIX/calls"
  export CUTOVER_FIX="$FIX"
  cat > "$FIX/mk" <<'MK'
#!/bin/bash
# mk <name> <addr> <port> <project> <policy>
F="$CUTOVER_FIX"; n=$(( $(ls "$F/c" | wc -l) + 100 )); while [ -d "$F/c/$n" ]; do n=$((n+1)); done
d="$F/c/$n"; mkdir -p "$d" "$F/proc/$n"
cid=$(printf '%064d' "$n" | tr '0123456789' 'abcdef0123')
echo "$cid" > "$d/cid"; echo "$1" > "$d/name"; echo "$2" > "$d/addr"; echo "$3" > "$d/port"
echo "$4" > "$d/project"; echo "$5" > "$d/policy"; echo true > "$d/running"
printf '0::/system.slice/docker-%s.scope\n' "$cid" > "$F/proc/$n/cgroup"
MK
  chmod +x "$FIX/mk"
}
state() {  # state <name>: "<running> <policy> <addr:port>" or "absent"
  for d in "$FIX"/c/*/; do [ -d "$d" ] || continue
    [ "$(cat "$d/name")" = "$1" ] && { echo "$(cat "$d/running") $(cat "$d/policy") $(cat "$d/addr"):$(cat "$d/port")"; return; }
  done; echo absent
}
holder() {  # who listens on :<port>
  sudo ss -lntpH "sport = :$1" | grep -oE 'pid=[0-9]+' | cut -d= -f2 | while read -r p; do cat "$FIX/c/$p/name"; done | head -1
}

# ── The code under test, lifted verbatim ──────────────────────────────────
load_code() {  # load_code [sed expr for the cutover step] [sed expr for the compose step]
  eval "$(sed -n '/^evict_socket_lib() {/,$p' "$COMPOSE_STEP" | sed "${2:-s/^\$//}")"
  eval "$(sed "${1:-s/^\$//}" "$CUT_STEP")"
  eval "$(sed -n '/^_engine_on_exit() {/,/^}/p' "$ENGINE")"
}

# Engine context: a host-network Go relay that takes :3119 from the Node relay.
BJ="$WORK/build.json"
printf '%s' '{"ports":{"app":3129},"containers":{"app":{"container_name":"c3bot-relay-go","protocol":"http","healthcheck":"/health"}},"deploy":{}}' > "$BJ"
COMPOSE="$WORK/docker-compose.yml"
printf '%s\n' '# generated' '{"services":{"c3bot-relay-go":{"container_name":"c3bot-relay-go","network_mode":"host","command":["/c3bot-relay","-listen","10.0.0.6:3119"],"environment":{"PORT":"3119"}}}}' > "$COMPOSE"

# deploy <variant>: one engine run of `step_compose; step_health; step_cutover_gate` while armed,
# in a subshell with the engine's EXIT handler; prints the exit status.
deploy() {
  (
    set -e
    log() { :; }; log_warn() { :; }; log_error() { :; }
    declared_container_names() { echo c3bot-relay-go; }
    ssh_with_retry() { bash -c "$2"; }
    ssh_run_detached() { printf '%s\n' "$2" > "$FIX/payload.$3.sh"; bash "$FIX/payload.$3.sh" >> "$FIX/remote.log" 2>&1; }
    DEPLOY_HOST=oci-apps; DEPLOY_PATH="$FIX/deploy"; COMPOSE_FILE="$COMPOSE"; SERVICE_DIR="$WORK"
    REMOTE_COMPOSE_REL=compose/docker-compose.yml; CURRENT_STEP=""; CUTOVER_GRACE=0
    trap _engine_on_exit EXIT
    CUTOVER_ARMED=1
    # step_compose, VM side: the real park lib + socket eviction + gate, then `up`.
    P="$(compose_bound_app_port "$COMPOSE_FILE" "$SERVICE_DIR/build.json")"
    { printf 'cd "%s"\n' "$DEPLOY_PATH"
      ship_park_lib
      evict_socket_pre "$P" "c3bot-relay-go "
      echo 'docker compose -f compose/docker-compose.yml --project-directory . down --remove-orphans'
      evict_socket_run "$P"
      ship_park_gate
      echo 'docker compose -f compose/docker-compose.yml --project-directory . up -d --no-build'
    } > "$FIX/compose.sh"
    CURRENT_STEP=compose
    sh -e "$FIX/compose.sh" >> "$FIX/remote.log" 2>&1
    CURRENT_STEP=health          # step_health stand-in: the fixture decides
    [ ! -f "$FIX/health_red" ]
    step_cutover_gate
    CUTOVER_ARMED=""
  ) > "$FIX/engine.out" 2>&1
  echo $?
}

# Fixture: the live Node relay holds 10.0.0.6:3119 (restart unless-stopped); Go not running yet.
start_world() {
  reset
  "$FIX/mk" c3bot-relay 10.0.0.6 3119 node unless-stopped
  echo c3bot-relay-go > "$FIX/new_name"; echo 10.0.0.6 > "$FIX/new_addr"; echo 3119 > "$FIX/new_port"
}

scenario_A() {  # new fails to start
  start_world; : > "$FIX/up_fails"
  rc=$(deploy)
  echo "rc=$rc node=$(state c3bot-relay) go=$(state c3bot-relay-go) holder=$(holder 3119) parked=$(state c3bot-relay.ship-parked) ledger=$([ -e "$FIX/deploy/.ship-parked" ] && echo present || echo gone)"
}
scenario_B() {  # new starts but its health probe never answers 2xx
  start_world
  rc=$(deploy)
  echo "rc=$rc node=$(state c3bot-relay) go=$(state c3bot-relay-go) holder=$(holder 3119)"
}
scenario_B2() {  # new starts healthy-looking but binds :3129, not the real :3119
  start_world; echo 3129 > "$FIX/new_port"; : > "$FIX/healthy"
  rc=$(deploy)
  echo "rc=$rc node=$(state c3bot-relay) go=$(state c3bot-relay-go) holder=$(holder 3119)"
}
scenario_C() {  # real takeover
  start_world; : > "$FIX/healthy"
  rc=$(deploy)
  [ -n "${CUTOVER_DEBUG:-}" ] && cat "$FIX/engine.out" "$FIX/remote.log" >&2
  echo "rc=$rc go=$(state c3bot-relay-go) holder=$(holder 3119) parked=$(state c3bot-relay.ship-parked) node=$(state c3bot-relay) ledger=$([ -e "$FIX/deploy/.ship-parked" ] && echo present || echo gone)"
}
scenario_E() {  # declared parity probe fails although /health is fine
  start_world; : > "$FIX/healthy"
  printf '%s' '{"ports":{"app":3129},"containers":{"app":{"container_name":"c3bot-relay-go","protocol":"http","healthcheck":"/health"}},"deploy":{"cutover_probe":"test -f \"$CUTOVER_FIX/parity_ok\" && test \"$PORT\" = 3119 && test \"$ADDR\" = 10.0.0.6"}}' > "$WORK/build.json"
  rc=$(deploy)
  out="rc=$rc node=$(state c3bot-relay) holder=$(holder 3119)"
  : > "$FIX/parity_ok"; start_world; : > "$FIX/healthy"; : > "$FIX/parity_ok"
  rc=$(deploy)
  echo "$out | with parity: rc=$rc holder=$(holder 3119)"
  printf '%s' '{"ports":{"app":3129},"containers":{"app":{"container_name":"c3bot-relay-go","protocol":"http","healthcheck":"/health"}},"deploy":{}}' > "$WORK/build.json"
}

RESTORED="true unless-stopped 10.0.0.6:3119"
printf '%s' '{"ports":{"app":3129},"containers":{"app":{"container_name":"c3bot-relay-go","protocol":"http","healthcheck":"/health"}},"deploy":{}}' > "$WORK/build.json"

echo "== A. new fails to start: old keeps serving =="
load_code
ck "A: ship red, Node restored running on :3119 with its own name and policy, nothing parked left" \
  "$(scenario_A)" "rc=1 node=$RESTORED go=absent holder=c3bot-relay parked=absent ledger=gone"
grep -q 'parked c3bot-relay as c3bot-relay.ship-parked' "$FIX/remote.log" && ck "A: the park is logged" ok ok || ck "A: the park is logged" "$(cat "$FIX/remote.log")" "a park line"
grep -q 'restored c3bot-relay: running again' "$FIX/remote.log" && ck "A: the restore is logged" ok ok || ck "A: the restore is logged" "$(cat "$FIX/remote.log")" "a restore line"
grep -q "Step 'compose' failed" "$FIX/engine.out" 2>/dev/null; ck "A: engine exit status stays the failure (1)" "$(scenario_A | cut -d' ' -f1)" "rc=1"

echo "== B. new is unhealthy: rollback =="
ck "B: ship red, new removed, Node restored on :3119" "$(scenario_B)" "rc=1 node=$RESTORED go=absent holder=c3bot-relay"
grep -q 'FAIL after 0s: .*GET http://10.0.0.6:3119/health did not answer 2xx' "$FIX/remote.log" \
  && ck "B: gate names the failing probe on the real address" ok ok || ck "B: gate names the failing probe on the real address" "$(grep cutover "$FIX/remote.log")" "GET http://10.0.0.6:3119/health"
start_world; : > "$FIX/healthy"; : > "$FIX/health_red"
ck "B': step_health red (crash loop) also restores Node" "$(deploy) $(state c3bot-relay)" "1 $RESTORED"

echo "== B2. new not on the real bound port: rollback =="
ck "B2: Go on :3129 instead of :3119 -> red, Node restored" "$(scenario_B2)" "rc=1 node=$RESTORED go=absent holder=c3bot-relay"

echo "== C. real takeover: succeeds =="
ck "C: green, Go owns :3119, parked Node deleted, ledger gone" "$(scenario_C)" \
  "rc=0 go=true unless-stopped 10.0.0.6:3119 holder=c3bot-relay-go parked=absent node=absent ledger=gone"
grep -q 'PASS: c3bot-relay-go owns 10.0.0.6:3119; GET http://10.0.0.6:3119/health 2xx' "$FIX/remote.log" \
  && ck "C: gate PASS names owner, address and probe" ok ok || ck "C: gate PASS names owner, address and probe" "$(grep cutover "$FIX/remote.log")" "PASS line"

echo "== D. nothing displaced: untouched =="
reset; echo c3bot-relay-go > "$FIX/new_name"; echo 10.0.0.6 > "$FIX/new_addr"; echo 3119 > "$FIX/new_port"
"$FIX/mk" other-svc 10.0.0.6 3500 other always; : > "$FIX/up_fails"
ck "D: failing redeploy with nothing parked: red, no restore, others untouched" "$(deploy) $(state other-svc) $(grep -c 'rename' "$FIX/calls")" "1 true always 10.0.0.6:3500 0"
grep -q 'nothing parked for this service' "$FIX/remote.log" && ck "D: restore is a no-op without a ledger" ok ok || ck "D: restore is a no-op without a ledger" "$(cat "$FIX/remote.log")" "no-op line"

echo "== E. declared parity probe =="
ck "E: cutover_probe fails -> red, Node back; passes -> green, Go holds :3119" "$(scenario_E)" "rc=1 node=$RESTORED holder=c3bot-relay | with parity: rc=0 holder=c3bot-relay-go"

echo "== F. park safety =="
start_world; "$FIX/mk" c3bot-relay-x 10.0.0.6 3119 node always; rm -rf "$FIX/c/100"
: > "$FIX/up_fails"; deploy >/dev/null
ck "F: restart policy 'always' restored on rollback" "$(state c3bot-relay-x)" "true always 10.0.0.6:3119"
start_world; : > "$FIX/rename_fails"; : > "$FIX/healthy"
ck "F: a container that cannot be parked is put back and 'up' is refused" "$(deploy) $(state c3bot-relay) $(state c3bot-relay-go)" "1 $RESTORED absent"

echo "== mutations: each must turn its scenario red =="
mut() {  # mut <label> <scenario> <expected-good> <cutover sed> <compose sed> [engine sed]
  load_code "$4" "$5"
  [ -n "${6:-}" ] && eval "$(sed -n '/^_engine_on_exit() {/,/^}/p' "$ENGINE" | sed "$6")"
  got="$($2)"
  if [ "$got" != "$3" ]; then ck "$1 is caught" ok ok; else ck "$1 is caught" "survived: $got" "a red scenario"; fi
  load_code
}
GOOD_A="rc=1 node=$RESTORED go=absent holder=c3bot-relay parked=absent ledger=gone"
GOOD_B="rc=1 node=$RESTORED go=absent holder=c3bot-relay"
GOOD_C="rc=0 go=true unless-stopped 10.0.0.6:3119 holder=c3bot-relay-go parked=absent node=absent ledger=gone"
mut "M1 EXIT handler without restore" scenario_A "$GOOD_A" '' '' 's/cutover_restore ||/true ||/'
mut "M2 gate without the probe" scenario_B "$GOOD_B" 's/^    curl -fsS -m 5 -o \/dev\/null "\$_cv_u" 2>\/dev\/null ||/    true ||/' ''
mut "M3 gate without port ownership" scenario_B2 "$GOOD_B" 's/if \[ -n "\$_cv_n" \] \&\& _es_mine "\$_cv_n"; then/if [ -n "$_cv_n" ]; then/; s/^    \[ -n "\$_cv_hit" \] || {/    true || {/' ''
mut "M4 eviction back to docker rm -f" scenario_A "$GOOD_A" '' 's/_ship_park "\$2" || true; return 0;/docker rm -f "$2" >\/dev\/null 2>\&1 || true; return 0;/'
mut "M5 commit keeps the parked container" scenario_C "$GOOD_C" 's/^  docker rm -f "\$_cx_n.ship-parked"/  : docker rm -f "$_cx_n.ship-parked"/' ''
park_once() { start_world; printf '%s\n' "$(ship_park_lib)" "_ship_park c3bot-relay" > "$FIX/p.sh"; (cd "$FIX/deploy" && sh -e "$FIX/p.sh" >/dev/null 2>&1); state c3bot-relay.ship-parked; }
ck "M6 baseline: the parked container is stopped with restart=no" "$(park_once)" "false no 10.0.0.6:3119"
load_code '' 's/^  docker update --restart=no "\$1"/  : docker update/'
[ "$(park_once)" != "false no 10.0.0.6:3119" ] && ck "M6 park without restart=no is caught" ok ok || ck "M6 park without restart=no is caught" survived "a parked policy != no"
load_code
mut "M7 gate ignoring deploy.cutover_probe" scenario_E "rc=1 node=$RESTORED holder=c3bot-relay | with parity: rc=0 holder=c3bot-relay-go" 's/\.deploy\.cutover_probe \/\/ empty/.deploy.no_such_key \/\/ empty/' ''

echo "== wiring =="
ck "engine sources the cutover step" "$(grep -c 'cloud-ship-container-step-deploy-cutover.sh \\' "$ENGINE")" "1"
ck "engine EXIT handler is _engine_on_exit" "$(grep -c '^trap _engine_on_exit EXIT$' "$ENGINE")" "1"
ck "ship/redeploy/rollout/compose/up arm before step_compose" "$(grep -cE 'CUTOVER_ARMED=1(; step_deploy)?(; step_compose|$)' "$ENGINE")" "5"
ck "every armed path runs step_cutover_gate" "$(grep -v '^ *#' "$ENGINE" | grep -c 'step_cutover_gate')" "5"
ck "no step installs its own EXIT trap (it would drop the restore)" "$(grep -c "trap '.*' EXIT" "$COMPOSE_STEP")" "0"
ck "no eviction deletes with docker rm -f any more" "$(grep -cE 'evicting .*docker rm -f' "$COMPOSE_STEP")" "0"
ck "standard payload runs the park gate before up (both variants)" "$(grep -c 'EVICT_SOCKET:+$EVICT_SOCKET; }$SHIP_PARK_GATE; docker compose $CF \\$ENV_FILE_FLAG up -d' "$COMPOSE_STEP")" "2"
ck "standard payload defines _ship_park (both variants)" "$(grep -c 'GATED_PROBE; $SHIP_PARK_DEF$' "$COMPOSE_STEP")" "2"
ck "custom payload emits the park lib and the gate" "$(grep -cE '^            ship_park_lib$|^            echo "\$SHIP_PARK_GATE"$' "$COMPOSE_STEP")" "2"

echo
if [ "$fail" -eq 0 ]; then echo "PASS ($pass assertions)"; exit 0; fi
echo "FAIL ($fail of $((pass+fail)))"
exit 1
