#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_system_cleanup_path.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2190 #2112 system-cleanup.nix must put the system tool directories on PATH before it asks for dpkg / rpm: the home-manager activation PATH has neither,
# so the package removal (unified-monitoring-agent, snapd, ...) was skipped without a word.
set -uo pipefail
cd "$(dirname "$0")/../.."
F=b_infra/_shared/vm-pilot/src/modules/infra/system-cleanup.nix
pass=0; fail=0
ck() { if [ "$2" = "$3" ]; then echo "  ok   $1"; pass=$((pass+1)); else echo "  FAIL $1 (want '$3', got '$2')"; fail=$((fail+1)); fi; }
order() { # order <file>: yes when an `export PATH` line comes before the first code line that asks for dpkg
  local pp dd; pp=$(grep -n '^[[:space:]]*PATH=.*export PATH' "$1" | head -1 | cut -d: -f1); dd=$(grep -n '^[[:space:]]*[^#[:space:]].*command -v dpkg' "$1" | head -1 | cut -d: -f1)
  [ -n "$pp" ] && [ -n "$dd" ] && [ "$pp" -lt "$dd" ] && echo yes || echo no; }
ck "PATH gets /usr/bin and /usr/sbin" "$(grep -c 'PATH="\$PATH:.*/usr/sbin:/usr/bin' "$F")" 1
ck "the PATH export comes before the first dpkg lookup" "$(order "$F")" yes
t=$(mktemp); grep -v 'export PATH' "$F" > "$t"
ck "mutation: the same file without the export is caught" "$(order "$t")" no
rm -f "$t"
BASH_BIN=$(command -v bash)
r=$(env -i PATH=/nonexistent "$BASH_BIN" -c 'command -v dpkg >/dev/null 2>&1 && echo found || echo missing'); ck "a minimal PATH does not see dpkg (the live failure)" "$r" missing
r=$(env -i PATH=/nonexistent "$BASH_BIN" -c 'PATH="$PATH:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"; export PATH; command -v ls >/dev/null 2>&1 && echo found || echo missing'); ck "after the export the system tools are found" "$r" found
echo "system-cleanup-path: $pass passed, $fail failed"; [ "$fail" -eq 0 ]
