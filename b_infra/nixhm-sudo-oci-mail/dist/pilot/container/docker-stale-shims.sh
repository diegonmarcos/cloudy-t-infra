#!/bin/sh

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : src/modules/container/docker-stale-shims.sh
# ║   Engine : b_infra/_shared/vm-pilot/build.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# ExecStartPre of docker.service (#2340): with KillMode=process and live-restore
# the containerd shims outlive dockerd on purpose. A shim is STALE only when no
# live process has it as parent (its container is gone); only those are killed,
# so live-restore keeps every running container. Never fails the unit start.
PROC="${DSS_PROC:-/proc}"
KILL="${DSS_KILL:-kill}"
WAIT="${DSS_WAIT:-3}"

# "pid ppid state" of every process
table=$(for s in "$PROC"/[0-9]*/status; do
  awk '/^Pid:/{p=$2} /^PPid:/{pp=$2} /^State:/{st=$2} END{if(p!="") print p, pp, st}' "$s" 2>/dev/null
done)

stale=""
for d in "$PROC"/[0-9]*; do
  [ "$(cat "$d/comm" 2>/dev/null)" = containerd-shim ] || continue
  tr '\0' ' ' < "$d/cmdline" 2>/dev/null | grep -q -- '-namespace moby ' || continue
  pid=${d##*/}
  # a zombie child is a dead container, not a live one
  printf '%s\n' "$table" | awk -v p="$pid" '$2 == p && $3 != "Z" {found=1} END{exit !found}' && continue
  stale="$stale $pid"
done
[ -n "$stale" ] || exit 0

echo "docker-stale-shims: killing containerd-shim without a container:$stale"
for p in $stale; do $KILL -TERM "$p" 2>/dev/null; done
sleep "$WAIT"
for p in $stale; do [ -d "$PROC/$p" ] && $KILL -KILL "$p" 2>/dev/null; done
exit 0
