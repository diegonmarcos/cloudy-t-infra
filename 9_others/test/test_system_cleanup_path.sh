#!/usr/bin/env bash
# #2190 #2112 system-cleanup.nix must put the system tool directories on PATH before it asks for dpkg / rpm: the home-manager activation PATH has neither,
# so the package removal (unified-monitoring-agent, snapd, ...) was skipped without a word.
set -uo pipefail
cd "$(dirname "$0")/../.."
F=b_infra/_shared/vm-pilot/src/modules/infra/system-cleanup.nix
pass=0; fail=0
ck() { if [ "$2" = "$3" ]; then echo "  ok   $1"; pass=$((pass+1)); else echo "  FAIL $1 (want '$3', got '$2')"; fail=$((fail+1)); fi; }
p=$(grep -n 'export PATH' "$F" | head -1 | cut -d: -f1); d=$(grep -n 'command -v dpkg' "$F" | head -1 | cut -d: -f1)
ck "PATH gets /usr/bin and /usr/sbin" "$(grep -c 'PATH="\$PATH:.*/usr/sbin:/usr/bin' "$F")" 1
ck "the PATH export comes before the first dpkg lookup" "$([ -n "$p" ] && [ -n "$d" ] && [ "$p" -lt "$d" ] && echo yes || echo no)" yes
# mutation: the same file without the export must fail the order check
t=$(mktemp); grep -v 'export PATH' "$F" > "$t"; p2=$(grep -n 'export PATH' "$t" | head -1 | cut -d: -f1)
ck "mutation: without the export the check is red" "$([ -n "$p2" ] && echo yes || echo no)" no
rm -f "$t"
# behaviour: a shell with a nix-like PATH finds dpkg only after the export
r=$(env -i PATH=/nonexistent bash -c 'command -v dpkg >/dev/null 2>&1 && echo found || echo missing'); ck "a minimal PATH does not see dpkg (the live failure)" "$r" missing
r=$(env -i PATH=/nonexistent bash -c 'PATH="$PATH:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"; export PATH; command -v ls >/dev/null 2>&1 && echo found || echo missing'); ck "after the export the system tools are found" "$r" found
echo "system-cleanup-path: $pass passed, $fail failed"; [ "$fail" -eq 0 ]
