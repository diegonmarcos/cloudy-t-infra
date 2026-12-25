#!/bin/sh

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_docker_start_robust_2340.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2340: docker.service robustness and the shed tiers on the 1 GB hub.
#   1. ExecStartPre kills only containerd shims that have no live container.
#   2. A start that systemd gave up on posts exactly one error alert with the cause.
#   3. The unit's retry is bounded and both helpers are wired and installed.
#   4. The swapfile rewrite is skipped on a small or swapped-out VM.
#   5. Every container of oci-analytics is in exactly one shed tier.
# Each property has a mutant that must turn it red.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"
M="$ROOT/b_infra/_shared/vm-pilot/src/modules"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0; ok(){ echo "  ok   $1"; }; bad(){ echo "  FAIL $1"; fail=1; }
check(){ d=$1; shift; if "$@"; then ok "$d"; else bad "$d"; fi; }
caught(){ d=$1; shift; if "$@"; then bad "mutant survived: $d"; else ok "mutant caught: $d"; fi; }

# ── 1. stale shims ─────────────────────────────────────────────────
proc_fixture() { # 100 = shim with a live container, 200 = shim with none, 300 = zombie child, 400 = other namespace
  rm -rf "$T/proc"; mkdir -p "$T/proc"
  p() { mkdir -p "$T/proc/$1"; printf 'State:\t%s\nPid:\t%s\nPPid:\t%s\n' "$3" "$1" "$2" > "$T/proc/$1/status"
        echo "$4" > "$T/proc/$1/comm"; printf '%s\0-namespace\0%s\0-id\0x\0' "$4" "${5:-moby}" > "$T/proc/$1/cmdline"; }
  p 100 1 S containerd-shim; p 101 100 S node
  p 200 1 S containerd-shim
  p 300 1 S containerd-shim; p 301 300 Z node
  p 400 1 S containerd-shim k8s.io
}
shims() { # $1 = script -> the pids it sent TERM to
  proc_fixture; : > "$T/killed"
  printf '#!/bin/sh\necho "$*" >> "%s/killed"\n' "$T" > "$T/kill"; chmod +x "$T/kill"
  DSS_PROC="$T/proc" DSS_KILL="$T/kill" DSS_WAIT=0 sh "$1" >/dev/null 2>&1 || echo nonzero >> "$T/killed"
  awk '$1 == "-TERM" {print $2} $1 == "nonzero"' "$T/killed" | sort | tr '\n' ' '
}
S="$M/container/docker-stale-shims.sh"
only_stale() { [ "$(shims "$1")" = "200 300 " ]; }
check "only shims without a live container are killed" only_stale "$S"
sed 's/&& continue$/\&\& :/' "$S" > "$T/m1.sh"; caught "kills live shims" only_stale "$T/m1.sh"
sed 's/ \&\& \$3 != "Z"//' "$S" > "$T/m2.sh"; caught "keeps a shim whose child is a zombie" only_stale "$T/m2.sh"

# ── 2. one alert with the cause ────────────────────────────────────
alert() { # $1 = script -> the curl calls
  mkdir -p "$T/bin"; : > "$T/curl"
  printf '#!/bin/sh\nprintf "%%s\\n" "failed to start containerd: timeout waiting for containerd to start"\n' > "$T/bin/journalctl"
  printf '#!/bin/sh\necho "$*" >> "%s/curl"\n' "$T" > "$T/bin/curl"
  printf '#!/bin/sh\n:\n' > "$T/bin/logger"; chmod +x "$T/bin"/*
  PATH="$T/bin:$PATH" VM=vm1 sh "$1" >/dev/null 2>&1
}
F="$M/container/docker-start-failed.sh"
one_alert() { alert "$1"; [ "$(wc -l < "$T/curl")" -eq 1 ] && grep -q 'timeout waiting for containerd' "$T/curl"; }
check "one alert, carrying the cause" one_alert "$F"
sed 's/&& exit 0$/\&\& :/' "$F" > "$T/m3.sh"; caught "posts on every base" one_alert "$T/m3.sh"

# ── 3. the unit ────────────────────────────────────────────────────
unit_ok() {
  for l in 'StartLimitBurst=8' 'StartLimitIntervalSec=1800' 'OnFailure=docker-start-failed.service' \
           'ExecStartPre=-/opt/scripts/docker-stale-shims.sh' 'ExecStart=/opt/scripts/docker-start-failed.sh'; do
    grep -qE "^ *$l\$" "$1" || return 1
  done
  grep -q 'cp -f "$SRC/docker-stale-shims.sh" /opt/scripts/' "$1" && grep -q 'cp -f "$SRC/docker-start-failed.service" /etc/systemd/system/' "$1"
}
check "bounded retry, shim cleanup and failure alert are wired" unit_ok "$M/container/init.nix"
sed '/StartLimitBurst=8/d' "$M/container/init.nix" > "$T/m4.nix"; caught "unbounded retry" unit_ok "$T/m4.nix"

# ── 4. swapfile rewrite guard ──────────────────────────────────────
guard() { # $1 = watchdog.nix, $2 = MemTotal kB, $3 = MemAvailable kB, $4 = swapped kB -> 0 when it would skip
  sed -n '/RAM_KB=\$(awk/,/^      fi$/p' "$1" | sed "s/''\\\${/\${/g" > "$T/guard.sh"
  [ -s "$T/guard.sh" ] || return 2
  printf 'MemTotal: %s kB\nMemAvailable: %s kB\n' "$2" "$3" > "$T/meminfo"
  printf 'Filename Type Size Used Priority\n/swapfile file 2097148 %s 10\n' "$4" > "$T/swaps"
  [ "$(SWAPFILE=/swapfile DSM_MEMINFO="$T/meminfo" DSM_SWAPS="$T/swaps" sh -c ". $T/guard.sh >/dev/null; echo ran")" != ran ]
}
W="$M/protection/watchdog.nix"
guard_ok() { guard "$1" 977096 270460 0 && guard "$1" 24000000 1000000 900000 && ! guard "$1" 24000000 9000000 100000; }
check "skips on 1 GB and when swap would not fit, runs otherwise" guard_ok "$W"
sed 's/-lt 2097152 \]/-lt 0 ]/' "$W" > "$T/m5.nix"; caught "rewrites on a 1 GB VM" guard_ok "$T/m5.nix"

# ── 5. every hub container has one tier ────────────────────────────
tiers_ok() {
  jq -e --slurpfile c "$ROOT/1_cloud-configs/dist/_cloud-data-consolidated.json" '
    .protection as $p | ($p.tier1_services + $p.tier2_services + $p.tier3_services) as $all
    | ($all | length) == ($all | unique | length)
      and (($c[0]._home_manager.vms["oci-analytics"].containers - $all) | length) == 0' "$1" >/dev/null
}
B="$ROOT/b_infra/nixhm-sudo-oci-analytics/build.json"
check "every oci-analytics container is in exactly one tier" tiers_ok "$B"
jq '.protection.tier2_services -= ["alerts-api"]' "$B" > "$T/m6.json"; caught "a container without a tier" tiers_ok "$T/m6.json"

[ "$fail" -eq 0 ] && echo PASS || echo FAILED
exit "$fail"
