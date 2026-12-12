#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/ship-host-sync-never-skipped.test.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2096: cloud-ship-orchestrate-vm.sh must not skip a service that declares
# deploy.host_sync as "unchanged". Its inputs (the vault profile bundle) are not
# under a_solutions/<dir>/src, so the change diff never lists it; the skip left
# phones with a stale bundle because step_host_sync never ran.
# Runs the REAL script on fixtures (stub build.sh per service, no VM, no network),
# then a PLANTED DEFECT (the exemption removed from a copy) that must go red.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SRC="$ROOT/1_cicd/src/scripts/cloud-ship-orchestrate-vm.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0
ok()  { echo "  ok    $1"; }
bad() { echo "  FAIL  $1"; fail=1; }

mkdir -p "$T/ws/a_solutions/svc-sync" "$T/ws/a_solutions/svc-plain" "$T/ws/a_solutions/svc-doc" "$T/ws/a_solutions/svc-changed"
cat > "$T/ws/build-gha.json" <<'JSON'
{"services":{"sync":{"vm":"vm1","dir":"svc-sync"},"plain":{"vm":"vm1","dir":"svc-plain"},"doc":{"vm":"vm1","dir":"svc-doc"},"changed":{"vm":"vm1","dir":"svc-changed"}}}
JSON
echo '{"deploy":{"host_sync":{"_doc":"x","profile_bundle":{"vault_dir":"v","host_dir":"/h","files":["a"]}}}}' > "$T/ws/a_solutions/svc-sync/build.json"
echo '{"deploy":{"host":"vm1"}}' > "$T/ws/a_solutions/svc-plain/build.json"
echo '{"deploy":{"host_sync":{"_doc":"only a doc key"}}}' > "$T/ws/a_solutions/svc-doc/build.json"
echo '{}' > "$T/ws/a_solutions/svc-changed/build.json"
for d in svc-sync svc-plain svc-doc svc-changed; do
  printf '#!/bin/sh\necho "SHIPPED %s"\n' "$d" > "$T/ws/a_solutions/$d/build.sh"
done

run() {  # $1 = script
  ( cd "$T/ws" && GITHUB_WORKSPACE="$T/ws" TRACE_DIR="$T/tr" CHANGED_DIRS="svc-changed" bash "$1" vm1 2>&1 )
}
out="$(run "$SRC")"
echo "$out" | grep -q 'SHIPPED svc-sync'      && ok "1: host_sync service ships although not in CHANGED_DIRS" || bad "1: host_sync service was skipped"
echo "$out" | grep -q 'SKIP plain (unchanged)' && ok "2: a plain unchanged service is still skipped"        || bad "2: plain service not skipped"
echo "$out" | grep -q 'SKIP doc (unchanged)'   && ok "3: a host_sync with only _doc keys is not an entry"    || bad "3: _doc-only host_sync kept the service"
echo "$out" | grep -q 'SHIPPED svc-changed'    && ok "4: a changed service ships"                            || bad "4: changed service did not ship"

# Planted defect: drop the exemption. The check in 1 must go red on this copy.
python3 - "$SRC" "$T/planted.sh" <<'PY'
import sys
s = open(sys.argv[1]).read()
a = s.index('    if [ "$_changed" -eq 0 ] && [ -f "a_solutions/${dir}/build.json" ]')
b = s.index('    if [ "$_changed" -eq 0 ]; then', a + 10)
open(sys.argv[2], "w").write(s[:a] + s[b:])
PY
pout="$(run "$T/planted.sh")"
if echo "$pout" | grep -q 'SHIPPED svc-sync'; then bad "5: planted defect (exemption removed) was NOT caught"
else ok "5: planted defect (exemption removed) skips the service, so check 1 goes red"; fi
exit $fail
