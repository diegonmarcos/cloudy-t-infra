# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/scripts/cloud-ship-container-step-deploy-hitless.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# Step: redeploy an edge service without a gap (#2420) — build.json deploy.hitless
# Sourced by cloud-ship-container-engine.sh — do not execute directly
#
# WHY. Every redeploy of the edge Caddy was `compose down` + `up`: the public socket was closed
# for the whole recreate, and the mail Worker's maddy and stalwart deliveries that fell into the
# gap were lost until the 3-hourly reconcile repaired them (#2379).
#
# HOW. The decision is taken ON THE VM, from what is running, not from CI flags:
#   * compose would not recreate it (`up --dry-run`), same image id, no secret changed, mounted files current
#       -> deploy.hitless.reload inside the running container (Caddy swaps config in-process).
#   * otherwise (new image, compose or env change) -> start the new one before stopping the old:
#       1. a standby (`compose run`, same definition: host network, volumes, env) starts beside
#          the running container; host-network listeners share the port (SO_REUSEPORT);
#       2. once the standby logs deploy.hitless.ready_log, deploy.hitless.drain closes the OLD
#          container's listeners; its open connections finish for drain_seconds;
#       3. `compose up --force-recreate` replaces the drained container by the new one;
#       4. once the new one is ready the standby is drained and removed.
#     The container that accepts connections is never stopped before another one accepts them.
#     A standby that never gets ready is removed and the running container is left untouched.
#     On a small host two instances are real memory pressure (the first swap on the 1 GB edge: the
#     load shedder stopped the standby and tier1-watchdog restarted the container mid-recreate, 30 s
#     gap). So: the swap waits for memory pressure below max_memory_pressure (else changes nothing),
#     holds tier1-watchdog like the compose path does, and checks the standby is still ready before
#     the old container is stopped; if it is not, the old one gets its listeners back (reload).
#   * every recreate (with or without a standby) first pulls the new image and runs deploy.hitless.validate
#     in a one-off container of the NEW image with the service's own env and mounts (caddy validate against
#     the rendered Caddyfile). Nothing is stopped until both passed; a failure changes nothing.
#   * a host smaller than min_overlap_host_mib (default 2048) gets NO standby: a new image or
#     compose definition is a plain `up --force-recreate`, with a short gap. Measured on the 1 GB
#     edge with a standby: memory PSI 60-64 %, the load shedder one sample from firing even with
#     the pressure gate. Config-only redeploys stay gapless there (reload).
# A service with no running container (first deploy, stopped stack) takes the normal compose path.
#
# build.json deploy.hitless = { container, service, reload, drain, ready_log, ready_timeout_seconds,
#   drain_seconds, mounted{<file under deploy path>: <path in container>}, require{file, contains}, sysctls[],
#   max_memory_pressure (PSI "some avg10" percent), pressure_wait_seconds, min_overlap_host_mib,
#   validate, stop_timeout_seconds (default 5: caddy closes its listeners at SIGTERM, so this is gap) }

hitless_declared() { [ -n "$(get_config deploy.hitless.container)" ]; }

# hitless_payload <secrets changed: ""|true>  — the VM-side POSIX sh script, run in $DEPLOY_PATH.
hitless_payload() {
    _hl_c="$(get_config deploy.hitless.container)"
    _hl_s="$(get_config deploy.hitless.service)"
    _hl_reload="$(get_config deploy.hitless.reload)"
    _hl_drain="$(get_config deploy.hitless.drain)"
    _hl_ready="$(get_config deploy.hitless.ready_log)"
    _hl_rt="$(get_config deploy.hitless.ready_timeout_seconds)"
    _hl_ds="$(get_config deploy.hitless.drain_seconds)"
    for _hl_v in "$_hl_c" "$_hl_s" "$_hl_reload" "$_hl_drain" "$_hl_ready"; do
        [ -n "$_hl_v" ] || { log_error "deploy.hitless needs container, service, reload, drain and ready_log"; return 1; }
    done
    _hl_mp="$(get_config deploy.hitless.max_memory_pressure)"; _hl_pw="$(get_config deploy.hitless.pressure_wait_seconds)"
    _hl_min="$(get_config deploy.hitless.min_overlap_host_mib)"
    _hl_validate="$(get_config deploy.hitless.validate)"; _hl_st="$(get_config deploy.hitless.stop_timeout_seconds)"
    case "${_hl_st:-5}${_hl_rt:-x}${_hl_ds:-x}${_hl_mp:-100}${_hl_pw:-600}${_hl_min:-2048}" in *[!0-9]*) log_error "deploy.hitless: the *_seconds and max_memory_pressure values must be integers"; return 1 ;; esac
    _hl_mounted="$(jq -r '.deploy.hitless.mounted // {} | to_entries[] | "\(.key)=\(.value)"' "$SERVICE_DIR/build.json" | tr '\n' ' ')" || return 1
    _hl_sysctls="$(jq -r '.deploy.hitless.sysctls // [] | .[]' "$SERVICE_DIR/build.json" | tr '\n' ' ')" || return 1

    _hl_rf="$(get_config deploy.hitless.require.file)"; _hl_rc="$(get_config deploy.hitless.require.contains)"

    printf 'cd "%s" || exit 1\n' "$DEPLOY_PATH"
    printf '_h_mp="%s"; _h_pw="%s"; _h_psi="${HITLESS_PSI_FILE:-/proc/pressure/memory}"\n' "${_hl_mp:-100}" "${_hl_pw:-600}"
    printf '_h_compose="%s"\n' "$REMOTE_COMPOSE_REL"
    printf '_h_min="%s"; _h_meminfo="${HITLESS_MEMINFO_FILE:-/proc/meminfo}"\n' "${_hl_min:-2048}"
    printf '_h_rf="%s"; _h_rq="$(echo %s | base64 -d)"\n' "$_hl_rf" "$(printf '%s' "$_hl_rc" | base64 -w0)"
    printf '_h_c="%s"; _h_s="%s"; _h_rt="%s"; _h_ds="%s"; _h_secrets="%s"\n' "$_hl_c" "$_hl_s" "$_hl_rt" "$_hl_ds" "${1:-}"
    printf '_h_st="%s"; _h_validate="$(echo %s | base64 -d)"\n' "${_hl_st:-5}" "$(printf '%s' "$_hl_validate" | base64 -w0)"
    printf '_h_cf="-f %s --project-directory ."; _h_mounted="%s"; _h_sysctls="%s"\n' "$REMOTE_COMPOSE_REL" "$_hl_mounted" "$_hl_sysctls"
    # base64: the declared commands carry quotes and JSON
    printf '_h_reload="$(echo %s | base64 -d)"\n' "$(printf '%s' "$_hl_reload" | base64 -w0)"
    printf '_h_drain="$(echo %s | base64 -d)"\n' "$(printf '%s' "$_hl_drain" | base64 -w0)"
    printf '_h_ready="$(echo %s | base64 -d)"\n' "$(printf '%s' "$_hl_ready" | base64 -w0)"
    cat <<'HITLESS'
set -e
if [ -f compose/.secrets ]; then
  [ -e .secrets ] || ln -sf compose/.secrets .secrets
fi
[ -f .secrets ] && _h_cf="$_h_cf --env-file .secrets"
_h_sb="$_h_c-standby"
_h_dc() { docker compose $_h_cf "$@"; }
_h_say() { echo "[hitless] $(date -u +%T) $*"; }

# wait until container $1 runs and has logged the declared ready line
_h_wait() {
  _h_w=0
  while [ "$_h_w" -lt "$_h_rt" ]; do
    [ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = true ] || { _h_say "$1 is not running"; break; }
    if docker logs "$1" 2>&1 | grep -F -- "$_h_ready" >/dev/null; then
      sleep 2
      [ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = true ] && return 0
      break
    fi
    sleep 1; _h_w=$((_h_w + 1))
  done
  _h_say "ERROR: $1 did not become ready within ${_h_rt}s; last log lines:" >&2
  docker logs --tail 40 "$1" 2>&1 | cut -c1-300 >&2 || true
  return 1
}

# a planned recreate: keep tier1-watchdog from restarting the container it sees stopped (as step_compose does)
_h_hold() { sudo -n touch /run/tier1-watchdog.hold 2>/dev/null || true; }
_h_ready_now() { [ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = true ]; }
_h_drop_standby() {
  docker rm -f "$_h_sb" >/dev/null 2>&1 || true
  # if the load shedder stopped it, it must not try to start it again
  sudo -n sed -i "/^$_h_sb\$/d" /run/load-shedder.shed-list 2>/dev/null || true
}

# deploy.hitless.validate in a one-off container of the NEW image (the service's env and mounts). Runs before
# anything is stopped. stdin closed: `compose run` would otherwise read the rest of a piped script.
_h_validate_new() {
  [ -n "$_h_validate" ] || return 0
  _h_say "validating the new image and config"
  _h_vc="$_h_c-validate"; docker rm -f "$_h_vc" >/dev/null 2>&1 || true
  _h_rc=0; timeout 300 docker compose $_h_cf run --rm --no-deps -T --name "$_h_vc" "$_h_s" sh -c "$_h_validate" </dev/null >.hitless-validate.log 2>&1 || _h_rc=$?
  docker rm -f "$_h_vc" >/dev/null 2>&1 || true
  sudo -n sed -i "/^$_h_vc\$/d" /run/load-shedder.shed-list 2>/dev/null || true
  if [ "$_h_rc" != 0 ]; then
    tail -n 20 .hitless-validate.log | cut -c1-300 >&2 || true
    rm -f .hitless-validate.log
    _h_say "ERROR: validate failed (exit $_h_rc): $_h_c was not touched" >&2
    return 1
  fi
  rm -f .hitless-validate.log
  _h_say "new image and config are valid"
}

# close the listeners of container $1, then give its open connections drain_seconds
_h_drain_one() {
  _h_rc=0; timeout 60 docker exec "$1" sh -c "$_h_drain" || _h_rc=$?
  # 124: the listeners are closed and a long request is still finishing
  [ "$_h_rc" = 0 ] || [ "$_h_rc" = 124 ] || { _h_say "ERROR: drain of $1 failed (exit $_h_rc)" >&2; return 1; }
  _h_say "$1 stopped accepting; ${_h_ds}s for its open connections"
  # $2: the container that must still be accepting meanwhile; stop waiting as soon as it is not
  _h_i=0
  while [ "$_h_i" -lt "$_h_ds" ]; do
    [ -z "${2:-}" ] || _h_ready_now "$2" || return 0
    sleep 1; _h_i=$((_h_i + 1))
  done
}

# two instances run side by side during a swap: the config must let each be addressed alone
if [ -n "$_h_rf" ] && ! grep -F -- "$_h_rq" "$_h_rf" >/dev/null; then
  _h_say "ERROR: $_h_rf does not contain '$_h_rq' (not re-rendered yet?): nothing changed" >&2
  exit 1
fi

_h_dc pull "$_h_s" || {
  for _h_i in $(_h_dc config --images "$_h_s"); do
    docker image inspect "$_h_i" >/dev/null 2>&1 || { _h_say "ERROR: $_h_i neither pullable nor cached: nothing changed" >&2; exit 1; }
  done
}
_h_img=$(_h_dc config --images "$_h_s" | head -1)
_h_want_img=$(docker image inspect -f '{{.Id}}' "$_h_img")
_h_have_img=$(docker inspect -f '{{.Image}}' "$_h_c")
# A rebuild of the SAME source pushes a new digest (a Build job that cannot read the VM rebuilds): the running image
# already carries that source, so keep its reference instead of recreating (#2420: a config redeploy must reload).
_h_src() { docker image inspect -f '{{index .Config.Labels "io.cloud.src-hash"}}' "$1" 2>/dev/null || true; }
if [ "$_h_want_img" != "$_h_have_img" ] && [ -f "$_h_compose" ]; then
  _h_ws=$(_h_src "$_h_img"); _h_hs=$(_h_src "$_h_have_img")
  if [ -n "$_h_ws" ] && [ "$_h_ws" != "<no value>" ] && [ "$_h_ws" = "$_h_hs" ]; then
    _h_ref=$(docker inspect -f '{{.Config.Image}}' "$_h_c")
    _h_say "new digest of the same source ($_h_ws): keeping the running image"
    sed -i "s#$_h_img#$_h_ref#g" "$_h_compose"
    _h_img=$_h_ref; _h_want_img=$_h_have_img
  fi
fi
# compose's own verdict: `config --hash` differs from the container's label on compose 2.30 even when nothing changed
_h_plan=$(_h_dc up -d --no-deps --no-build --pull never --dry-run "$_h_s" 2>&1) || _h_plan="Recreate (dry run failed)"

_h_why=""
[ "$_h_want_img" = "$_h_have_img" ] || _h_why="image changed"
case "$_h_plan" in *Recreat*) _h_why="${_h_why:+$_h_why, }compose definition changed" ;; esac
[ -z "$_h_secrets" ] || _h_why="${_h_why:+$_h_why, }secrets changed"
for _h_m in $_h_mounted; do
  _h_host=$(sha256sum "${_h_m%%=*}" | awk '{print $1}')
  _h_in=$(docker exec "$_h_c" sha256sum "${_h_m#*=}" | awk '{print $1}')
  [ "$_h_host" = "$_h_in" ] || _h_why="${_h_why:+$_h_why, }${_h_m%%=*} is not what the container mounts"
done

# a standby left by an interrupted run: the running container is ready, so it is surplus
docker rm -f "$_h_sb" >/dev/null 2>&1 || true

if [ -z "$_h_why" ]; then
  _h_say "only mounted config can differ: reload in place"
  docker exec "$_h_c" sh -c "$_h_reload" || { _h_say "ERROR: reload refused: the old config keeps serving" >&2; exit 1; }
  _h_say "reloaded $_h_c"
  exit 0
fi

_h_mib=$(awk '/^MemTotal:/ { printf "%d", $2 / 1024 }' "$_h_meminfo" 2>/dev/null || true)
if [ "${_h_mib:-0}" -lt "$_h_min" ]; then
  _h_say "$_h_why: host has ${_h_mib:-unknown} MiB (< $_h_min), no room for a second instance: recreate in place"
  _h_validate_new || exit 1
  _h_hold
  _h_say "stopping $_h_c and recreating it"
  _h_dc up -d --no-deps --no-build --pull never --force-recreate -t "$_h_st" "$_h_s"
  _h_wait "$_h_c" || exit 1
  _h_say "recreated $_h_c"
  exit 0
fi
_h_say "$_h_why: start the new container before stopping the old one"
_h_validate_new || exit 1
_h_w=0
while :; do
  _h_p=$(awk '/^some/ { split($2, a, "="); printf "%d", a[2] }' "$_h_psi" 2>/dev/null || true)
  [ "${_h_p:-0}" -ge "$_h_mp" ] || break
  [ "$_h_w" -lt "$_h_pw" ] || { _h_say "ERROR: memory pressure ${_h_p}% >= ${_h_mp}% for ${_h_pw}s: no room for a second instance, nothing changed" >&2; exit 1; }
  _h_say "memory pressure ${_h_p}% >= ${_h_mp}%: waiting"; sleep 10; _h_w=$((_h_w + 10))
done
_h_hold
for _h_k in $_h_sysctls; do sudo -n sysctl -qw "$_h_k" 2>/dev/null || _h_say "WARNING: could not set $_h_k"; done
_h_dc run -d --no-deps --name "$_h_sb" "$_h_s" >/dev/null
if ! _h_wait "$_h_sb"; then
  _h_drop_standby
  _h_say "ERROR: standby removed; $_h_c was not touched" >&2
  exit 1
fi
_h_say "$_h_sb is ready"
_h_hold
_h_drained=0; _h_drain_one "$_h_c" "$_h_sb" || _h_drained=1
if [ "$_h_drained" != 0 ] || ! _h_ready_now "$_h_sb"; then
  _h_say "ERROR: $_h_c did not drain, or $_h_sb was stopped meanwhile: giving $_h_c its listeners back" >&2
  docker exec "$_h_c" sh -c "$_h_reload" || _h_say "ERROR: reload of $_h_c failed" >&2
  _h_drop_standby
  exit 1
fi
_h_hold
_h_dc up -d --no-deps --no-build --pull never --force-recreate -t 5 "$_h_s"
# if the new one fails, the standby stays and keeps serving
_h_wait "$_h_c" || { _h_say "ERROR: $_h_sb keeps serving" >&2; exit 1; }
_h_say "$_h_c is ready"
_h_hold
# the new one serves: a standby that cannot be drained (stopped by the host) is simply removed
if _h_ready_now "$_h_sb"; then _h_drain_one "$_h_sb" || _h_say "WARNING: removing $_h_sb undrained"; fi
_h_drop_standby
_h_say "swap done"
HITLESS
}

# step_compose_hitless <declared container names>
# rc 0 done; rc 10 nothing running to hand over from (take the normal path); else failed.
step_compose_hitless() {
    _hs_c="$(get_config deploy.hitless.container)"
    _hs_state="$(ssh_with_retry "$DEPLOY_HOST" "docker inspect -f '{{.State.Running}}' '$_hs_c' 2>/dev/null || echo absent")" \
        || { log_error "hitless: cannot ask $DEPLOY_HOST about $_hs_c: nothing changed"; return 1; }
    case "$_hs_state" in
        *true*) ;;
        *) log "hitless: $_hs_c is not running on $DEPLOY_HOST: normal compose path"; return 10 ;;
    esac
    _hs_payload="$(hitless_payload "${SECRETS_CHANGED:-}")" || return 1
    ssh_run_detached "$DEPLOY_HOST" "$_hs_payload" "hitless-$(basename "$DEPLOY_PATH")"
}
