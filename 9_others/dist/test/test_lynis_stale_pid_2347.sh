#!/bin/sh

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_lynis_stale_pid_2347.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2347: a stale lynis PID file no longer fails every daily run; a live lynis keeps its file.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"
M="$ROOT/b_infra/_shared/vm-pilot/src/modules"; S="$M/security/lynis-stale-pid.sh"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0; ok(){ echo "  ok   $1"; }; bad(){ echo "  FAIL $1"; fail=1; }
run() { # $1 = script, $2 = cmdline of pid 42 ("" = no such process) -> "kept" or "removed"
  rm -rf "$T/proc"; mkdir -p "$T/proc"
  [ -n "$2" ] && { mkdir -p "$T/proc/42"; printf '%s\0' $2 > "$T/proc/42/cmdline"; }
  echo 42 > "$T/pid"
  LSP_PIDFILE="$T/pid" LSP_PROC="$T/proc" sh "$1" >/dev/null 2>&1 || { echo error; return; }
  [ -f "$T/pid" ] && echo kept || echo removed
}
good() { [ "$(run "$1" "")" = removed ] && [ "$(run "$1" "/usr/bin/sleep 9")" = removed ] && [ "$(run "$1" "/bin/sh /usr/sbin/lynis audit system")" = kept ]; }
good "$S" && ok "stale file removed, live lynis kept" || bad "stale-pid behaviour"
for m in 's/grep -q lynis/grep -q ./' 's/^rm -f .*/:/'; do
  sed "$m" "$S" > "$T/mut.sh"
  if good "$T/mut.sh"; then bad "mutant survived: $m"; else ok "mutant caught: $m"; fi
done
grep -q 'ExecStartPre=/opt/scripts/lynis-stale-pid.sh' "$M/security/lynis.nix" && grep -q './security/lynis.nix' "$M/default.nix" \
  && ok "drop-in wired and module imported" || bad "module not wired"
[ "$fail" -eq 0 ] && echo PASS || echo FAILED
exit "$fail"
