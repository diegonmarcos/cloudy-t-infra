# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/scripts/cloud-ship-container-step-deploy-cutover.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# Step: fail-closed cutover — settle the containers a deploy displaced (#1873)
# Sourced by cloud-ship-container-engine.sh — do not execute directly
#
# WHY. On 2026-12-09 08:19Z (Ship 48255805954) a relay cutover evicted the live
# c3bot-relay with `docker rm -f` and the replacement did not end up serving
# 10.0.0.6:3119; nothing listened there for ~35 minutes and the old container
# was gone, so the only way back was a revert and a new Ship. An eviction must
# be reversible until the new container has proven itself on the real port.
#
# HOW. The compose payload no longer deletes a container it evicts: _ship_park
# (ship_park_lib in cloud-ship-container-step-deploy-compose.sh) turns its
# restart policy off, stops it, renames it <name>.ship-parked and records
# `<name>|<restart policy>|<was running>` in $DEPLOY_PATH/.ship-parked. A plain
# redeploy of a service that displaces nothing leaves no ledger and is unchanged.
#
# The engine arms the cutover (CUTOVER_ARMED=1) right before step_compose and
# disarms it after step_cutover_gate. In between, ANY non-zero exit (compose
# `up` failing, post-hook, step_health, this gate, a cancelled job) reaches the
# engine's EXIT handler, which calls cutover_restore: the new containers go
# down and every parked container is renamed back, gets its restart policy
# again and, if it was running, is started again. The ship stays red.
#
# step_cutover_gate (only when the ledger is non-empty) is the proof the new
# container must give before the parked ones are deleted:
#   1. it OWNS the real bound port: for network_mode:host the port the rendered
#      compose binds (compose_bound_app_port — env PORT / <addr>:<port> argument,
#      else .ports.app), checked with ss -> pid -> cgroup -> container name, so
#      "something answers on the port" is not enough, it must be ours; for
#      bridged services every host binding of the compose is held by our
#      container (docker ps) and accepts a TCP connection;
#   2. it passes the service's declared probe: build.json deploy.cutover_probe
#      (a VM-side shell command, with PORT and ADDR exported; for a parity
#      tester), else an HTTP GET of the first containers.*.healthcheck path that
#      starts with "/" on <listen address>:<port> (2xx), else a TCP connect.
# Retried for CUTOVER_GRACE seconds (default 60). Pass -> parked containers
# deleted, ledger removed. Fail -> return 1 -> the EXIT handler restores.
#
# What this does NOT cover: a service's OWN previous containers. `docker
# compose down` removes those (same compose project); they are not parked and
# cannot be restored by this step. The cutover rule that follows from it: when
# one service takes another one's port, ship ONLY the taking service (its
# predecessor is a foreign container and is parked); move the predecessor in a
# later ship, after this gate passed.

_CUTOVER_LEDGER=".ship-parked"

# Names of the containers this compose creates (our new containers).
_cutover_composed_names() {
    _cx_n="$(grep -oE '"?container_name"?[[:space:]]*:[[:space:]]*"?[A-Za-z0-9_.-]+' "$COMPOSE_FILE" 2>/dev/null \
        | sed -E 's/.*:[[:space:]]*"?//' | sort -u | tr '\n' ' ' || true)"
    if [ -z "${_cx_n// /}" ]; then
        _cx_n="$(declared_container_names "$SERVICE_DIR/build.json" | tr '\n' ' ')" || return 1
    fi
    printf '%s\n' "$_cx_n"
}

# cutover_verify_payload <deploy path> <port|""> <our names> <host binds> <http path> <probe base64> <grace s>
# VM-side text (bash). Exit 0 = the new container owns the port and passes the probe.
cutover_verify_payload() {
    printf 'cd "%s" || exit 1\n' "$1"
    evict_socket_lib
    printf '_es_cnames="%s"\n_cv_port="%s"\n_cv_binds="%s"\n_cv_path="%s"\n_cv_grace="%s"\n' "$3" "$2" "$4" "$5" "$7"
    printf '_cv_probe="$(printf %%s "%s" | base64 -d)"\n' "$6"
    cat <<'CUTOVER_VERIFY'
_cv_check() {
  _cv_addr=""; _cv_ok=""
  if [ -n "$_cv_port" ]; then
    _cv_hit=$(_es_listeners "$_cv_port" | while read -r _cv_a _cv_p; do _cv_c=$(_es_cid "$_cv_p"); [ -n "$_cv_c" ] || continue; _cv_n=$(_es_name "$_cv_c"); if [ -n "$_cv_n" ] && _es_mine "$_cv_n"; then echo "$_cv_a $_cv_n"; break; fi; :; done)
    [ -n "$_cv_hit" ] || { echo "no container of this service ($_es_cnames) listens on :$_cv_port"; return 1; }
    _cv_addr=${_cv_hit%% *}
    _es_wild "$_cv_addr" && _cv_addr=127.0.0.1
    _cv_ok="${_cv_hit#* } owns $_cv_addr:$_cv_port"
  fi
  for _cv_hb in $_cv_binds; do
    _cv_h=$(docker ps --format '{{.Names}} {{.Ports}}' 2>/dev/null | grep -F "$_cv_hb->" | cut -d' ' -f1 | head -1)
    if [ -z "$_cv_h" ] || ! _es_mine "$_cv_h"; then echo "$_cv_hb is held by ${_cv_h:-nothing}, not by this service"; return 1; fi
    timeout 5 bash -c "exec 3<>/dev/tcp/${_cv_hb%:*}/${_cv_hb##*:}" 2>/dev/null || { echo "$_cv_hb refuses connections"; return 1; }
    _cv_ok="${_cv_ok:+$_cv_ok; }$_cv_h owns $_cv_hb"
  done
  if [ -n "$_cv_probe" ]; then
    PORT="$_cv_port" ADDR="$_cv_addr" timeout 120 bash -c "$_cv_probe" >/dev/null 2>&1 || { echo "the declared deploy.cutover_probe failed (${_cv_ok:-no port checked})"; return 1; }
    _cv_ok="${_cv_ok:+$_cv_ok; }deploy.cutover_probe passed"
  elif [ -n "$_cv_port" ] && [ -n "$_cv_path" ]; then
    _cv_u="http://$_cv_addr:$_cv_port$_cv_path"
    case "$_cv_addr" in *:*) _cv_u="http://[$_cv_addr]:$_cv_port$_cv_path" ;; esac
    curl -fsS -m 5 -o /dev/null "$_cv_u" 2>/dev/null || { echo "GET $_cv_u did not answer 2xx (${_cv_ok})"; return 1; }
    _cv_ok="$_cv_ok; GET $_cv_u 2xx"
  elif [ -n "$_cv_port" ]; then
    timeout 5 bash -c "exec 3<>/dev/tcp/$_cv_addr/$_cv_port" 2>/dev/null || { echo "$_cv_addr:$_cv_port refuses connections"; return 1; }
    _cv_ok="$_cv_ok; TCP connect ok"
  fi
  echo "$_cv_ok"
}
_cv_w=0
while :; do
  if _cv_why=$(_cv_check 2>&1); then echo "[cutover] PASS: $_cv_why"; exit 0; fi
  [ "$_cv_w" -ge "$_cv_grace" ] && break
  sleep 5; _cv_w=$((_cv_w + 5))
done
echo "[cutover] FAIL after ${_cv_grace}s: $_cv_why" >&2
exit 1
CUTOVER_VERIFY
}

# cutover_restore_payload <deploy path> <remote compose rel> <our names>
# VM-side text (bash). No ledger -> no-op. Otherwise: our new containers down,
# every parked container renamed back, restart policy restored, started if it ran.
cutover_restore_payload() {
    printf 'cd "%s" || exit 1\n_cx_rel="%s"\n_cx_names="%s"\n_cx_l="%s"\n' "$1" "$2" "$3" "$_CUTOVER_LEDGER"
    cat <<'CUTOVER_RESTORE'
[ -s "$_cx_l" ] || { echo "[cutover] nothing parked for this service: nothing to restore"; exit 0; }
echo "[cutover] ROLLBACK: taking the new containers down and restoring the parked ones"
ENV_FILE_FLAG="$([ -f compose/.secrets ] && echo --env-file compose/.secrets || { [ -f .secrets ] && echo --env-file .secrets; })"
[ -n "$_cx_rel" ] && docker compose -f "$_cx_rel" --project-directory . $ENV_FILE_FLAG down --remove-orphans >/dev/null 2>&1 || true
for _cx_c in $_cx_names; do docker rm -f "$_cx_c" >/dev/null 2>&1 || true; done
_cx_rc=0
while IFS='|' read -r _cx_n _cx_pol _cx_run; do
  [ -n "$_cx_n" ] || continue
  if ! docker rename "$_cx_n.ship-parked" "$_cx_n" >/dev/null 2>&1; then
    echo "[cutover] ERROR: could not rename $_cx_n.ship-parked back to $_cx_n: $_cx_n is NOT restored" >&2; _cx_rc=1; continue
  fi
  docker update --restart="${_cx_pol:-no}" "$_cx_n" >/dev/null 2>&1 || true
  if [ "$_cx_run" = true ]; then
    docker start "$_cx_n" >/dev/null 2>&1 || true
    if [ "$(docker inspect --format '{{.State.Running}}' "$_cx_n" 2>/dev/null)" = true ]; then
      echo "[cutover] restored $_cx_n: running again (restart policy ${_cx_pol:-no})"
    else
      echo "[cutover] ERROR: $_cx_n was renamed back but is not running" >&2; _cx_rc=1
    fi
  else
    echo "[cutover] restored $_cx_n (it was not running before this deploy; left stopped)"
  fi
done < "$_cx_l"
mv "$_cx_l" "$_cx_l.restored.$(date +%s)"
exit "$_cx_rc"
CUTOVER_RESTORE
}

# cutover_commit_payload <deploy path> — VM-side: delete the parked containers, drop the ledger.
cutover_commit_payload() {
    printf 'cd "%s" || exit 1\n_cx_l="%s"\n' "$1" "$_CUTOVER_LEDGER"
    cat <<'CUTOVER_COMMIT'
[ -s "$_cx_l" ] || exit 0
while IFS='|' read -r _cx_n _cx_pol _cx_run; do
  [ -n "$_cx_n" ] || continue
  docker rm -f "$_cx_n.ship-parked" >/dev/null 2>&1 || true
  echo "[cutover] deleted the parked $_cx_n (the new deploy passed the cutover gate)"
done < "$_cx_l"
rm -f "$_cx_l"
CUTOVER_COMMIT
}

step_cutover_gate() {
    CURRENT_STEP="cutover"
    { [ -n "$DEPLOY_HOST" ] && [ -n "$DEPLOY_PATH" ]; } || return 0
    _cx_ledger="$(ssh_with_retry "$DEPLOY_HOST" "cat '$DEPLOY_PATH/$_CUTOVER_LEDGER' 2>/dev/null || true")" \
        || { log_error "cutover: could not read $DEPLOY_PATH/$_CUTOVER_LEDGER on $DEPLOY_HOST: refusing to call the cutover done"; return 1; }
    if [ -z "$_cx_ledger" ]; then
        log "cutover: this deploy displaced no container: nothing to settle"
        return 0
    fi
    log "cutover: this deploy parked $(printf '%s\n' "$_cx_ledger" | cut -d'|' -f1 | tr '\n' ' ')- verifying the new container before they are deleted (#1873)"
    _cx_port=""
    if grep -q '"network_mode":"host"' "$COMPOSE_FILE" 2>/dev/null; then
        _cx_port="$(compose_bound_app_port "$COMPOSE_FILE" "$SERVICE_DIR/build.json")"
        case "$_cx_port" in *[!0-9]*) _cx_port="" ;; esac
    fi
    _cx_binds="$(grep -oE '"[0-9][0-9.]*:[0-9]+:[0-9]+"' "$COMPOSE_FILE" 2>/dev/null \
        | tr -d '"' | sed 's/:[0-9]*$//' | sort -u | tr '\n' ' ' || true)"
    _cx_path="$(jq -r '[.containers[]? | select((.protocol // "http") == "http") | .healthcheck | select(type == "string" and startswith("/"))][0] // empty' "$SERVICE_DIR/build.json" 2>/dev/null || true)"
    _cx_probe="$(jq -r '.deploy.cutover_probe // empty' "$SERVICE_DIR/build.json" 2>/dev/null || true)"
    _cx_names="$(_cutover_composed_names)" || return 1
    if [ -z "${_cx_port}${_cx_binds// /}" ] && [ -z "$_cx_probe" ]; then
        log "cutover: no bound port, host binding or deploy.cutover_probe to check: step_health (passed) is the verdict"
    else
        log "cutover: gate: port ${_cx_port:--} binds ${_cx_binds:--} probe $( [ -n "$_cx_probe" ] && echo deploy.cutover_probe || echo "${_cx_path:-tcp}") (grace ${CUTOVER_GRACE:-60}s)"
        if ! ssh_run_detached "$DEPLOY_HOST" \
                "$(cutover_verify_payload "$DEPLOY_PATH" "$_cx_port" "$_cx_names" "$_cx_binds" "$_cx_path" "$(printf '%s' "$_cx_probe" | base64 -w0)" "${CUTOVER_GRACE:-60}")" \
                "cutover-verify-$(basename "$DEPLOY_PATH")"; then
            log_error "cutover: the new container failed the cutover gate: the parked containers are restored and this ship is red"
            return 1
        fi
    fi
    if ssh_run_detached "$DEPLOY_HOST" "$(cutover_commit_payload "$DEPLOY_PATH")" "cutover-commit-$(basename "$DEPLOY_PATH")"; then
        log "cutover: verified; the parked containers are deleted"
    else
        log_warn "cutover: verified, but deleting the parked containers failed: they stay stopped as <name>.ship-parked"
    fi
    return 0
}

# Called by the engine's EXIT handler while CUTOVER_ARMED is set and the exit is non-zero.
cutover_restore() {
    { [ -n "$DEPLOY_HOST" ] && [ -n "$DEPLOY_PATH" ]; } || return 0
    log_warn "cutover: this deploy failed while armed: restoring any container it displaced (#1873)"
    _cx_names="$(_cutover_composed_names 2>/dev/null || true)"
    ssh_run_detached "$DEPLOY_HOST" "$(cutover_restore_payload "$DEPLOY_PATH" "$REMOTE_COMPOSE_REL" "$_cx_names")" \
        "cutover-restore-$(basename "$DEPLOY_PATH")"
}
