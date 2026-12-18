#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_tier1_hold_marker_parity.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# Test (#2184): the deploy writes the hold marker the tier1 watchdog honours.
# The path in the ship script and the default in tier1-apps.nix must be the
# same, the touch must come before `down`, and the grace must be 10 minutes.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
SHIP="$ROOT/1_cicd/src/scripts/cloud-ship-container-step-deploy-compose.sh"
NIX="$ROOT/b_infra/_shared/vm-pilot/src/modules/protection/tier1-apps.nix"
fail=0; ok(){ echo "  ok   $1"; }; bad(){ echo "  FAIL $1"; fail=1; }
nixp=$(sed -n 's/.*tier1HoldFile *= prot "tier1_hold_file" *"\([^"]*\)".*/\1/p' "$NIX")
shipp=$(sed -n 's/.*sudo -n touch \(\/run\/[^ ]*\) .*/\1/p' "$SHIP" | head -1)
[ -n "$nixp" ] && [ "$nixp" = "$shipp" ] && ok "marker path $nixp is the same in ship and watchdog" || bad "marker path differs (nix='$nixp' ship='$shipp')"
grep -q 'tier1HoldMax *= prot "tier1_hold_max_secs" *600;' "$NIX" && ok "grace is 600 s" || bad "grace is not 600 s"
# both compose PAYLOAD variants touch the marker on the line that runs `down`, before it
n=$(grep -c '^\$TIER1_HOLD_TOUCH; .*down --remove-orphans' "$SHIP")
[ "$n" -eq 2 ] && ok "both compose PAYLOADs touch the marker before down" || bad "marker touch in $n of 2 PAYLOADs"
[ "$fail" -eq 0 ] && echo PASS || echo FAILED; exit "$fail"
