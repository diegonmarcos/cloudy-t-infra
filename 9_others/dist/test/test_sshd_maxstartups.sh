#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_sshd_maxstartups.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# sshd MaxStartups must hold the fleet's own connection bursts. With 3:50:10 the Dagu DAGs that start on the same minute
# (12 dispatched at 2026-12-26 11:00) coincided with oci-apps dropping a mesh connection ("beginning MaxStartups throttling"). Connection sharing
# does not cover that: simultaneous first dials find no master yet. Floor: start >= 20, full >= 2 x start (random early
# drop band), and every dist copy of the module carries the source value.
set -u
ROOT="$(cd "$(dirname "$0")" && pwd)"
while [ ! -d "$ROOT/b_infra/_shared/vm-pilot" ] && [ "$ROOT" != "/" ]; do ROOT="$(dirname "$ROOT")"; done
MOD="$ROOT/b_infra/_shared/vm-pilot/src/modules/security/sshd-hardening.nix"
pass=0; fail=0
ck() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "  ok   $1"; else fail=$((fail+1)); echo "  FAIL $1 (want '$3', got '$2')"; fi; }
value() { sed -n 's/^MaxStartups \([0-9:]*\)$/\1/p' "$1"; }
sized() { # sized <module file> -> yes|no
  IFS=: read -r start rate full <<<"$(value "$1")"
  if [ "${start:-0}" -ge 20 ] && [ "${rate:-100}" -lt 100 ] && [ "${full:-0}" -ge $((2 * ${start:-0})) ]; then echo yes; else echo no; fi
}
want="$(value "$MOD")"
ck "exactly one MaxStartups directive" "$(value "$MOD" | grep -c .)" 1
ck "MaxStartups holds the DAG and CI bursts" "$(sized "$MOD")" yes
for d in "$ROOT"/b_infra/_shared/vm-pilot/dist/modules/security/sshd-hardening.nix "$ROOT"/b_infra/nixhm-sudo-*/dist/pilot/security/sshd-hardening.nix; do
  [ -f "$d" ] || continue
  ck "${d#"$ROOT"/} matches the source" "$(value "$d")" "$want"
done
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
sed 's/^MaxStartups .*/MaxStartups 3:50:10/' "$MOD" > "$W/mutant.nix"
ck "mutation: the old 3:50:10 is refused" "$(sized "$W/mutant.nix")" no
echo "sshd-maxstartups: passed $pass, failed $fail"; [ "$fail" -eq 0 ]
