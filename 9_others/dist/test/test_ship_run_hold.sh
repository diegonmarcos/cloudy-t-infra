#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_ship_run_hold.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2365 a Dagu redeploy must hold for the DAG runs in flight. The real step_compose is driven with stubbed ssh/rsync to
# build the payload it runs on the VM (custom script and standard path), and that payload is then executed against a
# stub docker that records the order of calls. Declared service: wait, interrupt before `down`, re-run after `up`; a
# failed `up` re-runs nothing and fails; a hold that cannot run does not block the deploy; a service without
# deploy.run_hold is untouched. Every rule is red under a mutant. SCRIPTS overrides the engine dir for mutants.
set -u
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SCRIPTS=${SCRIPTS:-$ROOT/1_cicd/src/scripts}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT INT TERM
fail=0
ck() { if [ "$2" = "$3" ]; then echo "  ok   $1"; else fail=$((fail+1)); echo "  FAIL $1 (want '$3', got '$2')"; fi; }

mkdir -p "$T/bin" "$T/svc" "$T/vm/compose"
cat > "$T/bin/docker" <<'STUB'
#!/bin/sh
case "$*" in
  info*) exit 0 ;;
  "exec "*) shift 4; echo "hold $*" >> "$CALLS"; [ -z "${HOLD_FAILS:-}" ] ;;
  *" down "*) echo down >> "$CALLS" ;;
  *" up "*) echo up >> "$CALLS"; [ -z "${UP_FAILS:-}" ] ;;
  *" pull"*) echo pull >> "$CALLS" ;;
  *"config --services"*) echo app ;;
  *) exit 0 ;;
esac
STUB
printf '#!/bin/sh\nexit 0\n' > "$T/bin/sudo"
chmod +x "$T/bin/docker" "$T/bin/sudo"

# build <scripts dir> <custom true|false> <declared 1|0> -> $T/payload: what step_compose runs on the VM
build() {
  rm -f "$T/payload" "$T/script"
  ( set +e
    S=$1; CUSTOM=$2; DECL=$3
    log() { :; }; log_warn() { :; }; log_error() { echo "ERR $*" >&2; }; log_success() { :; }
    ssh_with_retry() { return 0; }; ssh_run_detached() { return 0; }; ssh() { return 0; }
    rsync() { cp "$2" "$T/script"; }
    declared_container_names() { echo app; }
    get_config() {
      [ "$DECL" = 1 ] || return 0
      case "$1" in
        deploy.run_hold.container) echo dagu ;;
        deploy.run_hold.script) echo /var/lib/dagu/dags/lib/deploy-hold.sh ;;
        deploy.run_hold.max_wait_seconds) echo 1800 ;;
        deploy.run_hold.poll_seconds) echo 30 ;;
      esac
    }
    compose_run() { printf '%s\n' "$1" > "$T/payload"; return 0; }
    stop_on_demand_containers() { return 1; }
    . "$S/cloud-ship-container-step-deploy-compose.sh"
    . "$S/cloud-ship-container-step-deploy-run-hold.sh"
    DEPLOY_HOST=vm; DEPLOY_PATH="$T/vm"; SERVICE_DIR="$T/svc"; REMOTE_COMPOSE_REL=compose/docker-compose.yml
    COMPOSE_FILE="$T/vm/compose/docker-compose.yml"; COMPOSE_PRE_HOOK=""; COMPOSE_POST_HOOK=""; COMPOSE_FLAGS=""
    COMPOSE_CUSTOM=$CUSTOM; DOCKER_IMAGE_CHANGED=1; CONFIG_CHANGED=1; SSH_OPTS=""
    step_compose >/dev/null 2>&1 )
  [ "$2" != true ] || cp "$T/script" "$T/payload" 2>/dev/null
}
# run [HOLD_FAILS] [UP_FAILS] -> "rc|call,call,..."
run() {
  : > "$T/calls"
  ( cd "$T/vm" && PATH="$T/bin:$PATH" CALLS="$T/calls" HOLD_FAILS="${1:-}" UP_FAILS="${2:-}" bash "$T/payload" >/dev/null 2>&1 )
  echo "$?|$(tr '\n' ',' < "$T/calls")"
}
H=/var/lib/dagu/dags/lib/deploy-hold.sh
ORDER="pull,hold wait 1800 30,hold interrupt,down,up,hold rerun,"

suite() { # suite <scripts dir> -> prints one result line per rule
  local c
  for c in true false; do
    build "$1" "$c" 1
    echo "$c order $(run)"
    echo "$c holdfails $(run 1)"
    echo "$c upfails $(run '' 1 | sed 's/^[1-9][0-9]*|/nonzero|/')"
    build "$1" "$c" 0
    echo "$c undeclared $(run)"
  done
}
want() {
  local c
  for c in true false; do
    echo "$c order 0|$ORDER"
    echo "$c holdfails 0|$ORDER"
    echo "$c upfails nonzero|pull,hold wait 1800 30,hold interrupt,down,up,"
    echo "$c undeclared 0|pull,down,up,"
  done
}
# the stub `docker exec <c> sh <script> <args>` records the args only
got=$(suite "$SCRIPTS")
while IFS= read -r line; do
  ck "$line" "$(printf '%s\n' "$got" | grep -F -- "${line%% *|*}" | grep -cxF -- "$line")" "1"
done <<< "$(want)"
[ "$got" = "$(want)" ] || printf '%s\n' "$got"

mutant() { # mutant <name> <file> <sed expression>
  local m="$T/mut"
  rm -rf "$m"; cp -r "$SCRIPTS" "$m"
  sed -i "$3" "$m/$2"
  cmp -s "$SCRIPTS/$2" "$m/$2" && { ck "mutant '$1' anchor exists" no yes; return; }
  ck "mutant '$1' is red" "$([ "$(suite "$m" 2>/dev/null)" != "$(want)" ] && echo red || echo green)" red
}
R=cloud-ship-container-step-deploy-run-hold.sh
C=cloud-ship-container-step-deploy-compose.sh
mutant "no wait" $R 's/ wait \$_rh_max \$_rh_poll / true /'
mutant "no interrupt" $R 's/ interrupt ||/ true ||/'
mutant "no re-run" $R 's/ rerun ||/ true ||/'
mutant "a failed hold blocks the deploy" $R 's/|| echo \\"\[run-hold\] WARNING: could not wait[^"]*\\"//'
mutant "custom path without the hold" $C '/printf .*"\$RUN_HOLD_PRE"/d'
mutant "standard path without the hold" $C 's/\${RUN_HOLD_PRE:+\$RUN_HOLD_PRE; \$TIER1_HOLD_TOUCH; }//g'
ck "the engine sources the run-hold step" "$(grep -c 'cloud-ship-container-step-deploy-run-hold.sh' "$SCRIPTS/cloud-ship-container-engine.sh")" "1"

[ "$fail" = 0 ] || { echo "RED: $fail"; exit 1; }
echo GREEN
