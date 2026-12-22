#!/bin/sh

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_shedder_no_double_percent_2200.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2200: load-shedder.sh is a plain bash file (ExecStart=/opt/scripts/load-shedder.sh), not a systemd Exec
# line, so "%%" is never unescaped: alerts read "memPSI=37.08%% cpuPSI=86.22%%" and the deploy-failed marker
# got a literal "%FT%TZ" date. Rule: outside comments and the ${VAR%%.*} parameter expansions, no "%%" in
# the module text. Proven by a mutation that puts the WARN alert's doubled percent back.
set -u
ROOT="$(cd "$(dirname "$0")" && pwd)"
while [ ! -d "$ROOT/b_infra/_shared/vm-pilot/src/modules/protection" ] && [ "$ROOT" != "/" ]; do ROOT="$(dirname "$ROOT")"; done
F="$ROOT/b_infra/_shared/vm-pilot/src/modules/protection/load-shedder.nix"
fail=0; ok(){ echo "  ok   $1"; }; bad(){ echo "  FAIL $1"; fail=1; }
count() { grep -v '^[[:space:]]*#' "$1" | sed 's/[A-Za-z_]*%%\.\*}//g' | grep -c '%%'; }
n="$(count "$F")"; [ "$n" = 0 ] && ok "no doubled percent in messages" || bad "$n line(s) still print %%"
grep -q 'ntfy_send 3 "warn" "Memory pressure WARN" "memPSI=.*%' "$F" && ok "WARN alert still prints its percent" || bad "WARN alert lost its percent sign"
grep -q "CPU_I=''\${CPU%%.\*}" "$F" && ok "parameter expansions kept" || bad "\${CPU%%.*} expansion changed"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
sed 's/cpuPSI=\(..\${CPU}\)%/cpuPSI=\1%%/' "$F" > "$TMP/m.nix"
cmp -s "$TMP/m.nix" "$F" && bad "mutation changed nothing" || { [ "$(count "$TMP/m.nix")" != 0 ] && ok "mutation RED: doubled percent back in the WARN alert" || bad "mutation not caught"; }
[ "$fail" -eq 0 ] && echo PASS || { echo FAIL; exit 1; }
