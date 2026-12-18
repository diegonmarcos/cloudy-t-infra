# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/scripts/cloud-ship-container-step-image-gc.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# Step: image cleanup after a successful deploy (#2166, owner directive 2026-12-18: docker keeps no image history)
# Sourced by cloud-ship-container-engine.sh — do not execute directly.
# Runs the VM's /opt/scripts/image-gc.sh (vm-pilot module image-gc.nix): removes every image no RUNNING container uses, keeps the declared
# on-demand and job images, never touches volumes. Called only after step_cutover_gate passed (the parked containers are gone by then).
# Never fails a deploy: the deploy succeeded, the cleanup is housekeeping (the daily image-gc.timer retries).
step_image_gc() {
    [ -n "${DEPLOY_HOST:-}" ] && [ "$DEPLOY_HOST" != local ] || return 0
    log "image-gc: removing images no running container uses on $DEPLOY_HOST"
    ssh_with_retry "$DEPLOY_HOST" "sudo -n /opt/scripts/image-gc.sh 2>&1 | tail -6" \
        || log_warn "image-gc: could not run on $DEPLOY_HOST (the daily timer will)"
    return 0
}
