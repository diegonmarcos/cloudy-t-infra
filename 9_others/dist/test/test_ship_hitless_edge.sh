#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_ship_hitless_edge.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2420 an edge redeploy never leaves the public socket without a listener. The real step_compose is driven for a
# service with deploy.hitless, and the VM-side script it sends is executed against a stub docker that tracks which
# containers accept connections: after every docker call at least one must. Config only -> reload in place; new image,
# compose or secrets -> the new container is ready before the old one stops accepting. Every rule is red under a
# mutant (an engine that restarts with a gap included). SCRIPTS overrides the engine dir for mutants.
set -u
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SCRIPTS=${SCRIPTS:-$ROOT/1_cicd/src/scripts}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT INT TERM
fail=0
ck() { if [ "$2" = "$3" ]; then echo "  ok   $1"; else fail=$((fail+1)); echo "  FAIL $1 (want '$3', got '$2')"; fi; }

mkdir -p "$T/bin" "$T/svc" "$T/vm/compose" "$T/vm/configs"
: > "$T/vm/compose/docker-compose.yml"
printf 'cfg\n' > "$T/vm/configs/Caddyfile"
cat > "$T/svc/build.json" <<'JSON'
{"deploy":{"hitless":{"container":"edge","service":"edge","reload":"do-reload","drain":"do-drain",
"ready_log":"serving initial configuration","ready_timeout_seconds":2,"validate":"do-validate","drain_seconds":0,
"mounted":{"configs/Caddyfile":"/etc/caddy/Caddyfile"},
"require":{"file":"configs/Caddyfile","contains":"cfg"},
"max_memory_pressure":30,"pressure_wait_seconds":0}}}
JSON
# State: $S/<name>.{img,cfg,accept,ready}; a container exists while .img does.
cat > "$T/bin/docker" <<'STUB'
#!/bin/sh
alive() { ls "$S"/*.accept >/dev/null 2>&1; }
note() { echo "$*" >> "$CALLS"; alive || echo GAP >> "$CALLS"; }
start() { echo "$NEW_IMG" > "$S/$1.img"; echo "$NEW_CFG" > "$S/$1.cfg"
  if [ "$2" = ok ]; then : > "$S/$1.accept"; : > "$S/$1.ready"; fi; }
case "$*" in
  "inspect -f {{.State.Running}} "*) n=$4; [ -f "$S/$n.img" ] && { echo true; exit 0; }; exit 1 ;;
  "inspect -f {{.Image}} "*) cat "$S/$4.img" ;;
  "image inspect -f {{index"*) for n; do :; done; case "$n" in img1) echo "${OLD_SRC:-src1}" ;; *) echo src2 ;; esac ;;
  "image inspect -f"*) echo "$NEW_IMG" ;;
  "image inspect "*) [ -z "${PULL_FAILS:-}" ] ;;
  "inspect -f {{.Config.Image}} "*) echo repo/edge@old ;;
  *" pull "*) note pull; [ -z "${PULL_FAILS:-}" ] ;;
  *" config --images "*) echo repo/edge:latest ;;
  *" up -d "*" --dry-run "*) if [ "$(cat "$S/edge.cfg")" = "$NEW_CFG" ]; then echo " DRY-RUN MODE -  Container edge  Running"; else echo " DRY-RUN MODE -  Container edge  Recreate"; fi ;;
  *" run --rm "*" do-validate") note validate; [ -z "${VALIDATE_FAILS:-}" ] ;;
  "stop "*) rm -f "$S/edge.accept"; note stop ;;
  *" run -d "*) note standby-start; start edge-standby "${STANDBY:-ok}" ;;
  *" up -d "*) rm -f "$S/edge.img" "$S/edge.accept" "$S/edge.ready"; note up-stop-old; start edge "${NEWMAIN:-ok}"; note up-start-new ;;
  *" down "*) rm -f "$S"/edge.*; note down ;;
  "logs "*) for n; do :; done; [ -f "$S/$n.ready" ] && echo '{"msg":"serving initial configuration"}'; exit 0 ;;
  "exec edge sha256sum "*) [ -n "${STALE_MOUNT:-}" ] && { echo "0000  x"; exit 0; }; sha256sum "$PWD/configs/Caddyfile" ;;
  "exec "*) n=$2; for c; do :; done
      case "$c" in
        do-reload) : > "$S/$n.accept"; note "reload $n"; [ -z "${RELOAD_FAILS:-}" ] ;;
        do-drain) [ -n "${DRAIN_FAILS:-}" ] && { note "drain-failed $n"; exit 1; }
            rm -f "$S/$n.accept"
            # the load shedder stops the standby while the old container drains
            [ -n "${SHED:-}" ] && [ "$n" = edge ] && { rm -f "$S"/edge-standby.*; note shed-standby; return 0 2>/dev/null || exit 0; }
            note "drain $n" ;;
      esac ;;
  "rm -f "*) n=$3; rm -f "$S/$n.img" "$S/$n.cfg" "$S/$n.accept" "$S/$n.ready"; note "rm $n" ;;
  *) exit 0 ;;
esac
STUB
printf '#!/bin/sh\nexit 0\n' > "$T/bin/sudo"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/sleep"
chmod +x "$T/bin/docker" "$T/bin/sudo" "$T/bin/sleep"

# build <scripts dir> <custom true|false> <running yes|no> [secrets changed] -> $T/payload: what reaches the VM
build() {
  rm -f "$T/payload" "$T/rc"
  ( set +e
    log() { :; }; log_warn() { :; }; log_error() { echo "ERR $*" >&2; }
    ssh_with_retry() { case "$2" in "docker inspect -f '{{.State.Running}}' 'edge'"*) [ "$RUNNING" = yes ] && echo true || echo absent ;; esac; return 0; }
    ssh_run_detached() { case "$3" in hitless-*|compose-*) printf '%s\n' "$2" >> "$T/payload" ;; esac; return 0; }
    ssh() { return 0; }; rsync() { cp "$2" "$T/payload"; }; sleep() { :; }; assert_declared_containers_live() { return 0; }
    declared_container_names() { echo edge; }
    compose_run() { printf '%s\n' "$1" >> "$T/payload"; return 0; }
    stop_on_demand_containers() { return 1; }
    get_config() { jq -r ".$1 // empty" "$T/svc/build.json"; }
    . "$1/cloud-ship-container-step-deploy-compose.sh"
    . "$1/cloud-ship-container-step-deploy-hitless.sh"
    DEPLOY_HOST=vm; DEPLOY_PATH="$T/vm"; SERVICE_DIR="$T/svc"; REMOTE_COMPOSE_REL=compose/docker-compose.yml
    COMPOSE_FILE="$T/vm/compose/docker-compose.yml"; COMPOSE_PRE_HOOK=""; COMPOSE_POST_HOOK=""; COMPOSE_FLAGS=""
    COMPOSE_CUSTOM=$2; DOCKER_IMAGE_CHANGED=1; CONFIG_CHANGED=1; SSH_OPTS=""; SECRETS_CHANGED="${4:-}"; RUNNING=$3
    step_compose >/dev/null 2>&1 )
}
# run <running img> <running cfg> -> "rc|call,call,..."   (env: STANDBY NEWMAIN RELOAD_FAILS STALE_MOUNT)
run() {
  : > "$T/calls"; rm -rf "$T/state"; mkdir "$T/state"
  echo "$1" > "$T/state/edge.img"; echo "$2" > "$T/state/edge.cfg"; : > "$T/state/edge.accept"; : > "$T/state/edge.ready"
  printf 'some avg10=%s.00 avg60=0.00 avg300=0.00 total=0\n' "${PSI:-1}" > "$T/psi"
  printf 'MemTotal: %s kB\n' "${MEMKB:-8000000}" > "$T/meminfo"
  ( cd "$T/vm" && HITLESS_MEMINFO_FILE="$T/meminfo" HITLESS_PSI_FILE="$T/psi" PATH="$T/bin:$PATH" S="$T/state" CALLS="$T/calls" NEW_IMG=img2 NEW_CFG=cfg2 bash "$T/payload" >/dev/null 2>&1 )
  local rc=$?
  echo "$([ $rc = 0 ] && echo 0 || echo nonzero)|$(tr '\n' ',' < "$T/calls")"
}
SWAP="pull,validate,standby-start,drain edge,up-stop-old,up-start-new,drain edge-standby,rm edge-standby,"
suite() {
  local c
  for c in true false; do
    build "$1" "$c" yes
    echo "$c config-only $(run img2 cfg2)"
    echo "$c stale-mount $(STALE_MOUNT=1 run img2 cfg2)"
    echo "$c image $(run img1 cfg2)"
    echo "$c compose $(run img2 cfg1)"
    echo "$c reload-refused $(RELOAD_FAILS=1 run img2 cfg2)"
    echo "$c standby-fails $(STANDBY=bad run img1 cfg2)"
    echo "$c new-fails $(NEWMAIN=bad run img1 cfg2)"
    echo wrong > "$T/vm/configs/Caddyfile"
    echo "$c unrendered-config $(run img1 cfg2)"
    printf 'cfg\n' > "$T/vm/configs/Caddyfile"
    echo "$c validate-fails $(VALIDATE_FAILS=1 run img1 cfg2)"
    echo "$c small-host-validate-fails $(MEMKB=977096 VALIDATE_FAILS=1 run img1 cfg2)"
    echo "$c pull-fails $(PULL_FAILS=1 run img1 cfg2)"
    echo "$c memory-pressure $(PSI=60 run img1 cfg2)"
    echo "$c standby-shed $(SHED=1 run img1 cfg2)"
    echo "$c same-source-new-digest $(OLD_SRC=src2 run img1 cfg2)"
    echo "$c drain-fails $(DRAIN_FAILS=1 run img1 cfg2)"
    echo "$c small-host-image $(MEMKB=977096 run img1 cfg2)"
    echo "$c small-host-config $(MEMKB=977096 run img2 cfg2)"
    build "$1" "$c" yes true
    echo "$c secrets $(run img2 cfg2)"
    build "$1" "$c" no
    echo "$c not-running-uses-compose $(grep -c ' down ' "$T/payload" | sed 's/^[1-9].*/yes/')"
  done
}
want() {
  local c
  for c in true false; do
    echo "$c config-only 0|pull,reload edge,"
    echo "$c stale-mount 0|$SWAP"
    echo "$c image 0|$SWAP"
    echo "$c compose 0|$SWAP"
    echo "$c reload-refused nonzero|pull,reload edge,"
    echo "$c standby-fails nonzero|pull,validate,standby-start,rm edge-standby,"
    echo "$c new-fails nonzero|pull,validate,standby-start,drain edge,up-stop-old,up-start-new,"
    echo "$c unrendered-config nonzero|"
    echo "$c validate-fails nonzero|pull,validate,"
    echo "$c small-host-validate-fails nonzero|pull,validate,"
    echo "$c pull-fails nonzero|pull,"
    echo "$c memory-pressure nonzero|pull,validate,"
    echo "$c standby-shed nonzero|pull,validate,standby-start,shed-standby,GAP,reload edge,rm edge-standby,"
    echo "$c same-source-new-digest 0|pull,reload edge,"
    echo "$c drain-fails nonzero|pull,validate,standby-start,drain-failed edge,reload edge,rm edge-standby,"
    echo "$c small-host-image 0|pull,validate,up-stop-old,GAP,up-start-new,"
    echo "$c small-host-config 0|pull,reload edge,"
    echo "$c secrets 0|$SWAP"
    echo "$c not-running-uses-compose yes"
  done
}
# `rm -f` of a leftover standby is a no-op call recorded before the work: not part of the order under test
norm() { sed 's/rm edge-validate,//g; s/|pull,rm edge-standby,/|pull,/'; }
got=$(suite "$SCRIPTS" | norm)
while IFS= read -r line; do ck "$line" "$(printf '%s\n' "$got" | grep -cxF -- "$line")" "1"; done <<< "$(want)"
[ "$got" = "$(want)" ] || printf '%s\n' "$got"
ck "small host: stop only after pull and validate" "$(printf '%s\n' "$got" | grep -E ' small-host-image ' | grep -c '|pull,validate,up-stop-old,')" 2
# small-host-image: declared trade-off, no room for two instances
# standby-shed: the host stops the standby under the engine; the listeners come back with the next call (the reload)
ck "no call left the socket without a listener" "$(printf '%s\n' "$got" | grep -vE ' (standby-shed|small-host-image) ' | grep -c GAP)" "0"

mutant() { # mutant <name> <file> <sed expression>
  local m="$T/mut"
  rm -rf "$m"; cp -r "$SCRIPTS" "$m"
  sed -i "$3" "$m/$2"
  cmp -s "$SCRIPTS/$2" "$m/$2" && { ck "mutant '$1' anchor exists" no yes; return; }
  ck "mutant '$1' is red" "$([ "$(suite "$m" 2>/dev/null | norm)" != "$(want)" ] && echo red || echo green)" red
}
H=cloud-ship-container-step-deploy-hitless.sh
C=cloud-ship-container-step-deploy-compose.sh
mutant "engine restarts the edge with a gap (down + up)" $C 's/\[ -n "\$(get_config deploy.hitless.container)" \]/false/'
mutant "stop before start" $H 's/^_h_dc run -d --no-deps.*/_h_drain_one "$_h_c"\n&/'
mutant "old drained without waiting for the standby" $H 's/^if ! _h_wait "\$_h_sb"; then/if false; then/'
mutant "no drain: old stopped while the only listener" $H 's/^_h_dc run -d --no-deps.*/:/; s/^if ! _h_wait "\$_h_sb"; then/if false; then/'
mutant "standby removed when the new one failed" $H 's/^_h_wait "\$_h_c" || .*/_h_wait "$_h_c" || { docker rm -f "$_h_sb"; exit 1; }/'
mutant "new image reloaded in place" $H '/_h_why="image changed"/d'
mutant "compose change ignored" $H '/compose definition changed/d'
mutant "secrets change ignored" $H '/secrets changed"/d'
mutant "swap with a config that shares the admin port" $H '/does not contain/,+1 s/^  exit 1$/  :/'
mutant "swap despite memory pressure" $H 's/\[ "\${_h_p:-0}" -ge "\$_h_mp" \] || break/break/'
mutant "old stopped although the standby is gone" $H 's/^if \[ "\$_h_drained" != 0 \] || ! _h_ready_now "\$_h_sb"; then/if false; then/'
mutant "a standby on a host too small for two" $H 's/^if \[ "\${_h_mib:-0}" -lt "\$_h_min" \]; then/if false; then/'
mutant "standby left running when the drain fails" $H 's/_h_drain_one "\$_h_c" "\$_h_sb" || _h_drained=1/_h_drain_one "$_h_c" "$_h_sb"/'
mutant "a rebuild of the same source recreates the edge" $H 's/_h_img=\$_h_ref; _h_want_img=\$_h_have_img/:/'
mutant "stale mount ignored" $H '/is not what the container mounts/d'
mutant "old stopped before the pull" $H 's/^_h_dc pull "\$_h_s" || {$/docker stop "$_h_c"\n&/'
mutant "old stopped before the validate" $H 's/^  _h_validate_new || exit 1$/  docker stop "$_h_c"\n&/'
mutant "no validate before the recreate" $H 's/^  _h_validate_new || exit 1$/  :/'
mutant "a failed validate is ignored" $H 's/_h_validate_new || exit 1$/_h_validate_new || :/'
ck "the engine sources the hitless step" "$(grep -c 'cloud-ship-container-step-deploy-hitless.sh \\' "$SCRIPTS/cloud-ship-container-engine.sh")" "1"

# The edge services declare it (checked where the containers repo is checked out: lint-pipeline and dev trees).
CONTAINERS=""
for d in "$ROOT/a_solutions" "$ROOT/../edge2420-cloudy-u-containers" "$ROOT/../cloudy-u-containers"; do
  [ -f "$d/infra-sec_caddy-public/build.json" ] && { CONTAINERS=$d; break; }
done
if [ -z "$CONTAINERS" ]; then ck "containers checkout found" no yes; else
  for s in infra-sec_caddy-public infra-sec_caddy; do
    b="$CONTAINERS/$s/build.json"
    ck "$s declares deploy.hitless" "$(jq -r '.deploy.hitless | has("container") and has("service") and has("reload") and has("drain") and has("ready_log")' "$b")" true
    [ "$s" != infra-sec_caddy-public ] || ck "$s validates the new image before it stops the old" "$(jq -r '.deploy.hitless.validate // "" | startswith("caddy validate --config /etc/caddy/Caddyfile")' "$b")" true
    ck "$s hitless container is its declared container" "$(jq -r '.deploy.hitless.container == .containers.app.container_name' "$b")" true
    sock=$(jq -r '.caddy_config.global.admin_bind' "$b")
    ck "$s admin is a per-container socket (not a shared TCP port)" "${sock%%//*}" unix
    ck "$s reload and drain address that socket" "$(jq -r --arg a "$sock" '.deploy.hitless | (.reload|contains($a)) and (.drain|contains($a))' "$b")" true
  done
fi

[ "$fail" = 0 ] || { echo "RED: $fail"; exit 1; }
echo GREEN
