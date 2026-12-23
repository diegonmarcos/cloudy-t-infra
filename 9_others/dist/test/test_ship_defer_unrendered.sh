#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_ship_defer_unrendered.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2236: Ship leaves out the services the containers courier marked as not rendered yet.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd); s="$root/1_cicd/src/scripts/cloud-ship-detect-defer.sh"; fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2', want '$3'"; fail=1; fi; }
check "nothing deferred keeps all" "$(SHIP_CANDIDATES='a b' SHIP_DEFER='' bash "$s")" "a b"
check "a deferred service is left out" "$(SHIP_CANDIDATES='a b c ' SHIP_DEFER='b' bash "$s" 2>/dev/null)" "a c"
check "a name that only contains a deferred one stays" "$(SHIP_CANDIDATES='svc-a2 svc-a' SHIP_DEFER='svc-a' bash "$s" 2>/dev/null)" "svc-a2"
check "all deferred leaves nothing" "$(SHIP_CANDIDATES='a' SHIP_DEFER='a' bash "$s" 2>/dev/null)" ""
y="$root/1_cicd/src/cicd/ship.yml"
for want in 'SHIP_CP_DEFER: ${{ github.event.client_payload.defer }}' 'cloud-ship-detect-defer.sh'; do
  grep -qF "$want" "$y" && echo "ok   ship.yml has $want" || { echo "FAIL ship.yml lacks $want"; fail=1; }
done
# the drift guard itself is untouched: the engine still refuses a committed dist/ that is not the render
grep -rq 'step_verify_committed_dist' "$root/1_cicd/src" && echo "ok   the dist drift guard is still wired" || { echo "FAIL drift guard gone"; fail=1; }
exit $fail
