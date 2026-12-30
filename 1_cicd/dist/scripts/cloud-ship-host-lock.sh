# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/scripts/cloud-ship-host-lock.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# shellcheck shell=bash
# cloud-ship-host-lock.sh — one "Deploy → <vm>" job per HOST at a time (#2304). SOURCE it; it defines two functions.
#
# Why a lock on the host and not only a concurrency group: a job has ONE group, and the group is keyed on the
# runner (ship-deploy-<label> for self-hosted legs, ship-wg-runner for hosted ones), so a hosted leg and a
# self-hosted leg could deploy the same VM at the same time. The VM is the one thing every deploy shares.
#
#   ship_host_lock <ssh host> [wait seconds] [hold ceiling seconds]
#       waits for /tmp/ship-host-deploy.lock on <host> and holds it through a background ssh whose stdin is
#       this shell: the shell exiting, being killed or cancelled closes it, which frees the lock.
#       Returns 1 (never deploy without it) when the lock is not obtained.
#   ship_host_unlock
# Test: 9_others/test/test_ship_host_lock.sh.

ship_host_lock() {
  local host="${1:?host}" wait="${2:-1800}" hold="${3:-4900}" deadline rc said
  SHIP_LOCK_TMP="$(mktemp -d)" || return 1
  mkfifo "$SHIP_LOCK_TMP/in" || return 1
  deadline=$(( $(date +%s) + wait ))
  echo "[host-lock] waiting for the deploy lock on $host (up to ${wait}s)"
  while :; do
    : > "$SHIP_LOCK_TMP/out"
    # Only -n: the VM's first flock is busybox's, which has no -w, so the wait is this loop.
    # Single quotes only: the remote login shell may be fish.
    # shellcheck disable=SC2086
    ssh -o BatchMode=yes ${SHIP_LOCK_SSH_OPTS:-} "$host" "flock -n /tmp/ship-host-deploy.lock sh -c 'echo SHIP_LOCKED; exec timeout $hold cat >/dev/null'" \
      < "$SHIP_LOCK_TMP/in" > "$SHIP_LOCK_TMP/out" 2>&1 &
    SHIP_LOCK_PID=$!
    exec {SHIP_LOCK_FD}>"$SHIP_LOCK_TMP/in"
    while ! grep -qx SHIP_LOCKED "$SHIP_LOCK_TMP/out" && kill -0 "$SHIP_LOCK_PID" 2>/dev/null \
          && [ "$(date +%s)" -lt $(( deadline + 60 )) ]; do
      sleep "${SHIP_LOCK_POLL:-1}"
    done
    if grep -qx SHIP_LOCKED "$SHIP_LOCK_TMP/out"; then
      echo "[host-lock] holding the deploy lock on $host"; return 0
    fi
    exec {SHIP_LOCK_FD}>&-; SHIP_LOCK_FD=""
    kill "$SHIP_LOCK_PID" 2>/dev/null || true
    rc=0; wait "$SHIP_LOCK_PID" || rc=$?; SHIP_LOCK_PID=""
    # busy = flock -n exits 1 and says nothing; anything else is a fault and no amount of waiting cures it
    said="$(grep -v '^Warning: Permanently added' "$SHIP_LOCK_TMP/out" | tail -3)"
    if [ "$rc" != 1 ] || [ -n "$said" ]; then
      echo "::error::[host-lock] no deploy lock on $host: ssh/flock failed (rc=$rc): $said"
      break
    fi
    if [ "$(date +%s)" -ge "$deadline" ]; then
      echo "::error::[host-lock] no deploy lock on $host: another deploy still holds it after ${wait}s"
      break
    fi
    sleep "${SHIP_LOCK_RETRY:-10}"
  done
  ship_host_unlock
  return 1
}

ship_host_unlock() {
  if [ -n "${SHIP_LOCK_FD:-}" ]; then exec {SHIP_LOCK_FD}>&-; SHIP_LOCK_FD=""; fi
  if [ -n "${SHIP_LOCK_PID:-}" ]; then
    local i=0
    while kill -0 "$SHIP_LOCK_PID" 2>/dev/null && [ "$i" -lt 50 ]; do sleep 0.2; i=$((i+1)); done
    kill "$SHIP_LOCK_PID" 2>/dev/null || true
    wait "$SHIP_LOCK_PID" 2>/dev/null || true
    SHIP_LOCK_PID=""
  fi
  [ -n "${SHIP_LOCK_TMP:-}" ] && rm -rf "$SHIP_LOCK_TMP"
  SHIP_LOCK_TMP=""
  return 0
}
