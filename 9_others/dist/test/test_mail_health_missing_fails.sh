#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_mail_health_missing_fails.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2379 the mail health verdict fails while any Gmail message is missing from maddy or stalwart (a 5% allowance had it
# report OK with messages missing), and passes when none is. Runs the verdict block of cloud-health-mail-full.sh.
# A mutant that allows one missing message must be caught.
set -eu
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="$ROOT/1_cicd/src/ops/cloud-health-mail-full.sh"
BLOCK=$(awk '/^if \[ "\$GMAIL_COUNT" -ge 0 \]; then$/{f=1} f{print} f&&/^fi$/{exit}' "$SCRIPT")
[ -n "$BLOCK" ] || { echo "FAIL: verdict block not found"; exit 1; }

failures() { # block maddy_missing stalwart_missing -> number of FAIL_REASONS
  GMAIL_COUNT=100 MADDY_MISSING=$2 STALWART_MISSING=$3 bash -c 'set -u; FAIL_REASONS=(); TRANSPORT_FAILURES=(); eval "$1" >/dev/null; echo ${#FAIL_REASONS[@]}' _ "$1"
}
check() {
  [ "$(failures "$1" 0 0)" = 0 ] && [ "$(failures "$1" 1 0)" = 1 ] && [ "$(failures "$1" 0 1)" = 1 ] && [ "$(failures "$1" 5 5)" = 2 ]
}
check "$BLOCK" || { echo "FAIL: verdict is wrong for 0/0, 1/0, 0/1 or 5/5 missing"; exit 1; }
MUTANT=${BLOCK//_MISSING\" -gt 0/_MISSING\" -gt 1}
[ "$MUTANT" != "$BLOCK" ] || { echo "FAIL: mutant did not apply"; exit 1; }
if check "$MUTANT"; then echo "FAIL: mutant survived"; exit 1; fi
! grep -q 'missing_allowance' "$SCRIPT" || { echo "FAIL: an allowance is back"; exit 1; }
echo "ok   any missing message fails the mail health verdict; mutant caught"
