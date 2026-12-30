#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_ship_hitless_edge_runtime.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2420 the hitless payload against a real docker compose project and a real caddy, under a continuous probe: a config
# change (reload) and a new compose definition (standby swap) must lose no request; `down` + `up` must lose some (the
# probe is able to see a gap). Host network and admin unix sockets, as the edge services declare. Needs docker: it
# runs in lint-pipeline (registered tester); elsewhere without docker it reports SKIP, in CI that is a failure.
set -u
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SCRIPTS=${SCRIPTS:-$ROOT/1_cicd/src/scripts}
if ! docker info >/dev/null 2>&1 || ! docker compose version >/dev/null 2>&1; then
  [ -z "${GITHUB_ACTIONS:-}" ] || { echo "RED: no docker compose in CI"; exit 1; }
  echo "SKIP: no docker here (runs in lint-pipeline)"; exit 0
fi
T=$(mktemp -d)
P=hl$$; PORT=18420
D="$T/$P"
mkdir -p "$D/compose" "$D/configs" "$T/svc"
cleanup() { [ -z "${PROBE:-}" ] || kill $PROBE 2>/dev/null; docker rm -f "$P-edge" "$P-edge-standby" >/dev/null 2>&1; rm -rf "$T"; }
trap cleanup EXIT INT TERM
fail=0
ck() { if [ "$2" = "$3" ]; then echo "  ok   $1"; else fail=$((fail+1)); echo "  FAIL $1 (want '$3', got '$2')"; fi; }

caddyfile() { printf '{\n\tadmin unix//run/caddy-admin.sock\n\tauto_https off\n\tgrace_period 10s\n}\n:%s {\n\trespond "%s"\n}\n' "$PORT" "$1" > "$D/configs/Caddyfile"; }
compose() { cat > "$D/compose/docker-compose.yml" <<YML
services:
  edge:
    image: caddy:2
    container_name: $P-edge
    network_mode: host
    init: true
    restart: "no"
    environment:
      GENERATION: "$1"
    volumes:
      - ./configs/Caddyfile:/etc/caddy/Caddyfile:ro
YML
}
base="caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile --address unix//run/caddy-admin.sock"
drain="echo '{\"admin\":{\"listen\":\"unix//run/caddy-admin.sock\"}}' > /tmp/d.json && caddy reload --config /tmp/d.json --address unix//run/caddy-admin.sock"
jq -n --arg c "$P-edge" --arg r "$base" --arg d "$drain" '{deploy:{hitless:{container:$c,service:"edge",reload:$r,drain:$d,
  ready_log:"serving initial configuration",ready_timeout_seconds:60,validate:"caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile",stop_timeout_seconds:1,drain_seconds:3,
  mounted:{"configs/Caddyfile":"/etc/caddy/Caddyfile"},require:{file:"configs/Caddyfile",contains:"admin unix//run/caddy-admin.sock"},
  sysctls:["net.ipv4.tcp_migrate_req=1"]}}}' > "$T/svc/build.json"

# the VM-side script, built by the engine's own function
payload() {
  ( log() { :; }; log_error() { echo "ERR $*" >&2; }
    get_config() { jq -r ".$1 // empty" "$T/svc/build.json"; }
    . "$SCRIPTS/cloud-ship-container-step-deploy-hitless.sh"
    DEPLOY_PATH="$D"; SERVICE_DIR="$T/svc"; REMOTE_COMPOSE_REL=compose/docker-compose.yml
    hitless_payload "" )
}
body() { curl -s -m 2 "http://127.0.0.1:$PORT/"; }
# A lost request is stamped with curl's exit code and time, to place it among the [hitless] phase lines.
# hitless-stress.yml raises HITLESS_PROBES (parallel clients) and HITLESS_SWAPS to hunt a rare loss.
probe() { while :; do if curl -sf -m 2 -o /dev/null "http://127.0.0.1:$PORT/"; then echo ok; else echo "fail $? $(date -u +%T.%3N)"; fi; sleep 0.02; done; }
probe_start() { : > "$T/probe"; PROBE=""; for _ in $(seq "${HITLESS_PROBES:-1}"); do probe >> "$T/probe" & PROBE="$PROBE $!"; done; sleep 1; }
probe_stop() { sleep 1; kill $PROBE 2>/dev/null; wait $PROBE 2>/dev/null; N=$(wc -l < "$T/probe"); F=$(grep -c '^fail' "$T/probe"); }

caddyfile one; compose 1
( cd "$D" && docker compose -f compose/docker-compose.yml --project-directory . up -d >/dev/null 2>&1 ) || { echo "RED: compose up failed"; exit 1; }
for _ in $(seq 60); do [ "$(body)" = one ] && break; sleep 1; done
ck "first start serves" "$(body)" one

caddyfile two; payload > "$T/p.sh"
probe_start; ( sh "$T/p.sh" ) > "$T/out" 2>&1; rc=$?; probe_stop
cat "$T/out"; echo "probe reload: $N requests, $F failed"
ck "reload run succeeds" "$rc" 0
ck "reload took the in-place path" "$(grep -c 'reload in place' "$T/out")" 1
ck "reload applied the new config" "$(body)" two
ck "reload lost no request ($N sent)" "$F" 0

for gen in $(seq 2 $((1 + ${HITLESS_SWAPS:-3}))); do
  caddyfile "gen$gen"; compose "$gen"; payload > "$T/p.sh"
  probe_start; ( sh "$T/p.sh" ) > "$T/out" 2>&1; rc=$?; probe_stop
  cat "$T/out"; echo "probe swap $gen: $N requests, $F failed"; grep '^fail' "$T/probe"
  ck "swap $gen succeeds" "$rc" 0
  ck "swap $gen took the standby path" "$(grep -c 'swap done' "$T/out")" 1
  ck "swap $gen serves the new config" "$(body)" "gen$gen"
  ck "swap $gen lost no request ($N sent)" "$F" 0
done
ck "no standby left" "$(docker ps -aq --filter "name=^$P-edge-standby$" | wc -l)" 0

# #2420 small host (no standby): validate in the new definition before the old one is stopped
export HITLESS_MEMINFO_FILE="$T/meminfo"; printf 'MemTotal: 977096 kB\n' > "$T/meminfo"
old=$(docker inspect -f '{{.Id}}' "$P-edge")
printf '{\n\tadmin unix//run/caddy-admin.sock\n}\n:%s {\n\tno_such_directive\n}\n' "$PORT" > "$D/configs/Caddyfile"; compose bad; payload > "$T/p.sh"
probe_start; ( sh "$T/p.sh" ) > "$T/out" 2>&1; rc=$?; probe_stop
cat "$T/out"; echo "probe invalid config: $N requests, $F failed"
ck "invalid config is refused" "$([ "$rc" != 0 ] && echo yes || echo no)" yes
ck "invalid config: the old container was not touched" "$(docker inspect -f '{{.Id}}' "$P-edge")" "$old"
ck "invalid config lost no request ($N sent)" "$F" 0
caddyfile small; compose small; payload > "$T/p.sh"
probe_start; ( sh "$T/p.sh" ) > "$T/out" 2>&1; rc=$?; probe_stop
cat "$T/out"; echo "probe small host recreate: $N requests, $F failed"
ck "small host recreate succeeds" "$rc" 0
ck "small host validated before it recreated" "$(grep -oE 'config are valid|and recreating it' "$T/out" | tr '\n' ' ')" "config are valid and recreating it "
ck "small host serves the new config" "$(body)" small
ck "no validate container left" "$(docker ps -aq --filter "name=^$P-edge-validate$" | wc -l)" 0
unset HITLESS_MEMINFO_FILE

# mutant: the old way. The same probe must see it, or the zeros above prove nothing.
compose 5
probe_start; ( cd "$D" && docker compose -f compose/docker-compose.yml --project-directory . down >/dev/null 2>&1 && docker compose -f compose/docker-compose.yml --project-directory . up -d >/dev/null 2>&1 ); probe_stop
echo "probe down+up: $N requests, $F failed"
ck "mutant 'down + up' loses requests" "$([ "$F" -gt 0 ] && echo red || echo green)" red

[ "$fail" = 0 ] || { echo "RED: $fail"; exit 1; }
echo GREEN
