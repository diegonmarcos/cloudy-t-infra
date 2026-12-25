#!/bin/sh

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : b_infra/nixhm-sudo-oci-analytics/src/pilot/security/lynis-stale-pid.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-nix-homemanager-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# ExecStartPre of lynis.service (#2347). A run that was killed leaves
# /run/lynis.pid behind, and `lynis --cronjob` then exits 1 on every later day
# ("PID file exists"). The file is removed only when the process it names is not
# a running lynis, so a real concurrent run still fails the unit.
PIDFILE="${LSP_PIDFILE:-/run/lynis.pid}"
PROC="${LSP_PROC:-/proc}"
[ -f "$PIDFILE" ] || exit 0
pid=$(tr -cd '0-9' < "$PIDFILE")
if [ -n "$pid" ] && tr '\0' ' ' < "$PROC/$pid/cmdline" 2>/dev/null | grep -q lynis; then
  exit 0
fi
echo "lynis-stale-pid: removing $PIDFILE (pid ${pid:-none} is not a running lynis)"
rm -f "$PIDFILE"
