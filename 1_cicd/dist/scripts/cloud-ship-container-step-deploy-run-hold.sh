# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/scripts/cloud-ship-container-step-deploy-run-hold.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# Step helper: hold a recreate while the service has work in flight (#2365). Sourced by cloud-ship-container-engine.sh;
# step_compose calls run_hold_lines and puts the two results into the compose payload it runs on the VM.
#
# A Dagu redeploy used to kill every DAG run in flight and leave it recorded as failed. A service that declares
# deploy.run_hold {container, script, max_wait_seconds, poll_seconds} has its script (inside that container) do:
#   RUN_HOLD_PRE   just before `down`, after the image pull: `wait` while runs are live, at most max_wait_seconds,
#                  then `interrupt` whatever is still live (stopped and recorded "interrupted by deploy", not failed;
#                  the runs are named in this ship log and in the service's ledger).
#   RUN_HOLD_POST  after `up`: `rerun` the interrupted runs that declare themselves idempotent, once.
# The wait runs inside the detached payload, so the ship job waits with it; its poll lines keep the ssh idle timer alive.
# A hold that cannot run (container down, API unreadable) warns and the deploy goes on: a broken service must stay
# deployable. Guard: 9_others/test/test_ship_run_hold.sh.
run_hold_lines() {
    RUN_HOLD_PRE=""; RUN_HOLD_POST=""
    _rh_c="$(get_config deploy.run_hold.container)"
    [ -n "$_rh_c" ] || return 0
    _rh_s="$(get_config deploy.run_hold.script)"
    _rh_max="$(get_config deploy.run_hold.max_wait_seconds)"
    _rh_poll="$(get_config deploy.run_hold.poll_seconds)"
    case "$_rh_c$_rh_s" in *[!A-Za-z0-9_./-]*) log_error "deploy.run_hold: container and script must be plain names/paths"; return 1 ;; esac
    [ -n "$_rh_s" ] || { log_error "deploy.run_hold.script is required"; return 1; }
    for _rh_n in "$_rh_max" "$_rh_poll"; do
        case "$_rh_n" in ''|*[!0-9]*) log_error "deploy.run_hold: max_wait_seconds and poll_seconds must be integers (got '$_rh_max' '$_rh_poll')"; return 1 ;; esac
    done
    RUN_HOLD_PRE="docker exec $_rh_c sh $_rh_s wait $_rh_max $_rh_poll || echo \"[run-hold] WARNING: could not wait for runs in $_rh_c, deploying anyway\"; docker exec $_rh_c sh $_rh_s interrupt || echo \"[run-hold] WARNING: could not record interrupted runs in $_rh_c\""
    RUN_HOLD_POST="docker exec $_rh_c sh $_rh_s rerun || echo \"[run-hold] WARNING: re-run of interrupted runs failed in $_rh_c\""
    log "run-hold: a recreate of $_rh_c waits up to ${_rh_max}s for its runs in flight"
}
