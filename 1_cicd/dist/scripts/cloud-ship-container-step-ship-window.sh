# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/scripts/cloud-ship-container-step-ship-window.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# Step: declared ship window for the alert probes (#2343)
# Sourced by cloud-ship-container-engine.sh — do not execute directly
#
# A ship replaces containers (compose down, then up), so the service is briefly unreachable by design. The ship says so: ship-window-start
# before the replacement, ship-window-end once the new containers passed their health gate, or when the ship fails. The probes of that one
# service wait at most 10 minutes. A marker that cannot be written is only a warning: with no window the probes alert as usual.
SHIP_WINDOW_OPEN=""
_ship_window_post() {   # <step> <true|false>
    [ -n "${DEPLOY_HOST:-}" ] || return 0
    _sw_url="$(jq -r '.url // empty' "${SHIP_WINDOW_DECL:-$STEPS_DIR/../../src/ship-window.json}" 2>/dev/null)" || _sw_url=""
    [ -n "$_sw_url" ] || { log_warn "ship window: no url declared, no $1 marker"; return 0; }
    _sw_svc="$(basename "$SERVICE_DIR" | tr -cd 'A-Za-z0-9_.:-')"
    # shellcheck disable=SC2086
    ssh $SSH_OPTS "$DEPLOY_HOST" "curl -fsS -m 10 -o /dev/null -X POST -H 'content-type: application/json' -d '{\"service\":\"$_sw_svc\",\"step\":\"$1\",\"success\":$2}' '$_sw_url'" >/dev/null 2>&1 \
        || log_warn "ship window: the $1 marker of $_sw_svc was not written (probes get no grace)"
    return 0
}
ship_window_open() { SHIP_WINDOW_OPEN=1; _ship_window_post ship-window-start true; }
ship_window_close() {   # <true|false>
    [ -n "${SHIP_WINDOW_OPEN:-}" ] || return 0
    SHIP_WINDOW_OPEN=""
    _ship_window_post ship-window-end "${1:-true}"
}
