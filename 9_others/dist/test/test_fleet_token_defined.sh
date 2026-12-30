#!/bin/sh

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_fleet_token_defined.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2491: the container engine must define fleet_token, which its steps call. It did not: every deploy logged
# "fleet_token: command not found" and no VM was logged into ghcr.io with the fleet token.
# Runs the engine's own step-loading loop, then asks for the function. Proven by a mutant without the file.
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT INT TERM
fail=0
check() { # engine file -> 0 when its step loop yields a working fleet_token
  sed -n '/^for _step in/,/^unset _step/p' "$1" > "$T/loop.sh"
  [ -s "$T/loop.sh" ] || return 1
  out=$(env -i PATH="$PATH" HOME="$T" GH_TOKEN_REPO=stub STEPS_DIR="$2" bash -c 'log_warn() { :; }; . "$0"; fleet_token' "$T/loop.sh" 2>/dev/null) || return 1
  [ "$out" = stub ]
}
for d in src dist; do
  S="$ROOT/1_cicd/$d/scripts"
  if check "$S/cloud-ship-container-engine.sh" "$S"; then echo "  ok   $d engine defines fleet_token"; else echo "  FAIL $d engine lacks fleet_token"; fail=1; fi
  if (cd "$T" && env -i PATH="$PATH" HOME="$T" GH_TOKEN_REPO=stub CLOUD_ROOT="$ROOT" bash -c '. "$0"; [ "$(fleet_token)" = stub ]' "$S/cloud-ship-lib.sh"); then
    echo "  ok   $d lib defines fleet_token"; else echo "  FAIL $d lib lacks fleet_token"; fail=1; fi
done
sed '/^    cloud-ship-fleet-token.sh \\$/d' "$ROOT/1_cicd/src/scripts/cloud-ship-container-engine.sh" > "$T/mutant.sh"
if check "$T/mutant.sh" "$ROOT/1_cicd/src/scripts"; then echo "  FAIL mutant passed"; fail=1; else echo "  ok   mutant without the file is red"; fi
exit $fail
