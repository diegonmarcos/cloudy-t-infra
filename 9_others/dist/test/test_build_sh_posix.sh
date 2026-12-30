#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_build_sh_posix.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# `sh build.sh <command>` is the documented way in, and /bin/sh is dash on the CI runners and the builder
# image. build.sh and everything it SOURCES must therefore stay POSIX sh: a `${BASH_SOURCE[0]}` added to
# cloud-ship-lib.sh made `sh build.sh workflow` die with "Bad substitution" while bash kept working.
# Runs the real dispatcher and libraries under dash against a stub workflow engine (nothing is generated),
# then proves the check red on a mutant carrying that exact bashism.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
command -v dash >/dev/null 2>&1 || { echo "::error::dash is required"; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "::error::jq is required"; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; ok(){ echo "  ok   $*"; }; bad(){ echo "  FAIL $*"; fail=1; }
S=1_cicd/src/scripts
mkdir -p "$T/$S" "$T/9_others"
cp "$ROOT/build.sh" "$ROOT/config.json" "$T/"
cp "$ROOT/$S/cloud-ship-lib.sh" "$ROOT/$S/cloud-ship-fleet-token.sh" "$ROOT/$S/cloud-ship-repo-workflow-gen.sh" "$T/$S/"
printf '#!/bin/sh\necho WORKFLOW-ENGINE-REACHED\n' > "$T/9_others/build.sh"; chmod +x "$T/9_others/build.sh"

run() { (cd "$T" && env -i PATH="$PATH" HOME="$T" CI=1 dash build.sh "$1" 2>&1); }
if out="$(run workflow)" && printf '%s' "$out" | grep -q WORKFLOW-ENGINE-REACHED; then ok "dash build.sh workflow reaches the workflow engine"
else bad "dash build.sh workflow: $out"; fi
if out="$(run help)"; then ok "dash build.sh help"; else bad "dash build.sh help: $out"; fi
# the sourced library must still define fleet_token under dash
if (cd "$T" && env -i PATH="$PATH" HOME="$T" CI=1 GH_TOKEN_REPO=stub CLOUD_ROOT="$T" dash -c '. "$CLOUD_ROOT/'"$S"'/cloud-ship-lib.sh"; [ "$(fleet_token)" = stub ]'); then ok "lib defines fleet_token under dash"
else bad "lib does not define fleet_token under dash"; fi

# shellcheck disable=SC2016  # the literal bashism, not its expansion
printf '%s\n' ': "${BASH_SOURCE[0]:-$0}"' >> "$T/$S/cloud-ship-lib.sh"
if run workflow >/dev/null 2>&1; then bad "mutant with an array subscript in the sourced lib still passes"; else ok "mutant with an array subscript in the sourced lib is red"; fi
exit "$fail"
