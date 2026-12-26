#!/bin/bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_compose_recreate_scope.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# A redeploy recreates only what this ship changed. Drives the REAL step_compose (and the rsync step's
# record seed) against a stateful docker stub that does what compose does: `up -d` recreates a service
# whose image or config moved, `down` removes every container, --force-recreate replaces the named ones.
# Each mutant puts one way of restarting too much (or too little) back and must turn the case red.
set -u
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
pass=0; fail=0
ck() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "  ok   $1"; else fail=$((fail+1)); echo "  FAIL $1 (want '$3', got '$2')"; fi; }

mkdir -p "$W/bin"
cat > "$W/bin/sudo" <<'STUB'
#!/bin/sh
[ "$1" = -n ] && shift
[ "$1" = touch ] && exit 0
exec "$@"
STUB
# $F/want/<svc> = image+config of the new render; $F/c/<svc> = "<container id> <image+config>"
cat > "$W/bin/docker" <<'STUB'
#!/bin/bash
F="$FIX"
new() { n=$(( $(cat "$F/seq") + 1 )); echo "$n" > "$F/seq"; echo "id$n $(cat "$F/want/$1")" > "$F/c/$1"; echo "$1" >> "$F/recreated"; }
case "$1" in
  info) exit 0 ;;
  inspect) case "$*" in *compose.project*) echo app ;; *.Name*) echo "/${!#}" ;; *) echo true ;; esac; exit 0 ;;
  update|stop|start) exit 0 ;;
  rename) echo "$2" >> "$F/parked"; rm -f "$F/c/$2"; exit 0 ;;
  compose)
    shift
    while :; do case "$1" in -f|--project-directory|--env-file) shift 2 ;; *) break ;; esac; done
    verb=$1; shift
    case "$verb" in
      config) case "$*" in *--services*) ls "$F/want" ;; *--images*) : ;; *) echo "name: app" ;; esac ;;
      pull) : ;;
      down) rm -f "$F"/c/* ;;
      ps) s=${!#}; [ -f "$F/c/$s" ] && cut -d' ' -f1 "$F/c/$s" ;;
      up)
        force=""; keep=""; svcs=""
        while [ $# -gt 0 ]; do case "$1" in --force-recreate) force=1 ;; --no-recreate) keep=1 ;; --pull) shift ;; -*) ;; *) svcs="$svcs $1" ;; esac; shift; done
        [ -n "$svcs" ] || svcs=$(ls "$F/want")
        for s in $svcs; do
          if [ ! -f "$F/c/$s" ] || [ -n "$force" ]; then new "$s"
          elif [ -z "$keep" ] && [ "$(cut -d' ' -f2 "$F/c/$s")" != "$(cat "$F/want/$s")" ]; then new "$s"; fi
        done ;;
    esac ;;
esac
exit 0
STUB
chmod +x "$W/bin/"*

# run <steps dir> <custom true|false> <change> -> the services recreated by that redeploy
run() {
  local steps=$1 custom=$2 change=$3 F="$W/fix"
  rm -rf "$F"; mkdir -p "$F/c" "$F/want" "$F/vm/conf" "$F/vm/data" "$F/dist/compose" "$F/dist/conf" "$F/svc"
  echo 0 > "$F/seq"
  for s in app waker; do echo v1 > "$F/want/$s"; echo "old-$s v1" > "$F/c/$s"; done
  printf '%s\n' '# GENERATED' "{\"services\":{\"app\":{\"container_name\":\"app\",\"volumes\":[\"./conf:/etc/app:ro\",\"./data:/data\",\"vol:/v\"]},\"waker\":{\"container_name\":\"waker\",\"volumes\":[\"$F:/opt/containers:ro\"]}}}" > "$F/dist/compose/docker-compose.yml"
  echo one > "$F/dist/conf/app.conf"
  cp -r "$F/dist/." "$F/vm/"
  echo '{"containers":{"app":{"container_name":"app"},"waker":{"container_name":"waker"}}}' > "$F/svc/build.json"
  (
    set -e -o pipefail
    export PATH="$W/bin:$PATH" FIX="$F" HOME="$F"
    unset GHCR_PULL_TOKEN
    log() { :; }; log_warn() { :; }; log_error() { echo "$*" >&2; }
    get_config() { :; }
    declared_container_names() { printf '%s\n' app waker; }
    assert_declared_containers_live() { :; }
    ssh() { bash -c "${!#}"; }
    ssh_with_retry() { bash -c "$2"; }
    ssh_run_detached() { case "$3" in ghcr-*) return 0 ;; esac; bash -c "$2"; }
    compose_run() { bash -c "$1"; }
    rsync() { cp "${@: -2:1}" "$F/vm/${!###*/}"; }
    sleep() { :; }
    . "$steps/cloud-ship-container-step-deploy-compose.sh"
    . "$steps/cloud-ship-container-step-deploy-cutover.sh"
    DEPLOY_HOST=vm; DEPLOY_PATH="$F/vm"; DIST_DIR="$F/dist"; SERVICE_DIR="$F/svc"; SSH_OPTS=""
    COMPOSE_FILE="$F/dist/compose/docker-compose.yml"; REMOTE_COMPOSE_REL=compose/docker-compose.yml
    COMPOSE_FLAGS=""; COMPOSE_PRE_HOOK=""; COMPOSE_POST_HOOK=""; COMPOSE_CUSTOM=$custom; CONFIG=""
    seed_mount_record
    case "$change" in
      image)  echo v2 > "$F/want/app" ;;
      mount)  echo two > "$F/dist/conf/app.conf" ;;
      data)   echo written-by-app > "$F/vm/data/db" ;;
    esac
    cp -r "$F/dist/." "$F/vm/"   # the rsync
    DOCKER_IMAGE_CHANGED=1       # what `redeploy` exports
    step_compose
  ) > "$F/log" 2>&1 || { echo "step_compose failed: $(tail -3 "$F/log")"; return; }
  [ ! -s "$F/parked" ] || echo "parked:$(tr '\n' ' ' < "$F/parked")"
  sort "$F/recreated" 2>/dev/null | tr '\n' ' '
}

STEPS="$ROOT/1_cicd/src/scripts"
for custom in false true; do
  echo "== compose custom=$custom"
  ck "nothing changed: nothing recreated"           "$(run "$STEPS" $custom none)"  ""
  ck "data a service writes is not config"          "$(run "$STEPS" $custom data)"  ""
  ck "changed image: only that service"             "$(run "$STEPS" $custom image)" "app "
  ck "changed bind-mounted config: only its service" "$(run "$STEPS" $custom mount)" "app "
done

# mutant <name> <sed expr on the compose step> <change> <the correct answer>
mutant() {
  rm -rf "$W/m"; cp -r "$STEPS" "$W/m"
  sed -i "$2" "$W/m/cloud-ship-container-step-deploy-compose.sh"
  cmp -s "$W/m/cloud-ship-container-step-deploy-compose.sh" "$STEPS/cloud-ship-container-step-deploy-compose.sh" && { ck "$1 applies" no yes; return; }
  got=$(run "$W/m" false "$3")
  ck "$1 is caught" "$([ "$got" = "$4" ] && echo survived || echo caught)" caught
}
mutant "M1 the pipeline force-recreates again" 's/^        _RECREATE=""$/        _RECREATE="--force-recreate"/' none ""
mutant "M2 up keeps the old containers"        's/up -d --remove-orphans "\$@"/up -d --no-recreate "$@"/' image "app "
mutant "M3 mounted files are not forced"       's/--pull never --force-recreate \$_su_s/--pull never --no-recreate $_su_s/' mount "app "
mutant "M4 own containers are evicted again"   's/then return 0; fi$/then :; fi/' none ""

echo "--- $pass passed, $fail failed"
[ "$fail" -eq 0 ]
