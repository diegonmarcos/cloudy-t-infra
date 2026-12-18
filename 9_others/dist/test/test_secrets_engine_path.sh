#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_secrets_engine_path.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# Test (#2202): the secrets engine path the dagu sync_secrets DAG runs exists, is executable and still offers `sync`.
# The DAG (cloudy-u-containers infra-obs_dagu/src/dags/sync_secrets.yaml, env ENGINE_REL) clones this repo and runs
# 2_secrets/src/engines/secrets.sh; on 2026-12-18 it ran a path that no longer existed (exit 127 every hour). Moving the engine
# now turns THIS tester red in the same commit, not an hourly alert on oci-apps.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
fail=0; ok(){ echo "  ok   $1"; }; bad(){ echo "  FAIL $1"; fail=1; }

check_engine() { # $1 = repo root; prints the failing reason, returns 1 on failure
  local e="$1/2_secrets/src/engines/secrets.sh"
  [ -f "$e" ] || { echo "engine missing: 2_secrets/src/engines/secrets.sh"; return 1; }
  [ -x "$e" ] || { echo "engine not executable: 2_secrets/src/engines/secrets.sh"; return 1; }
  grep -q 'sync)' "$e" || { echo "engine has no sync verb"; return 1; }
  [ -d "$1/2_secrets/src/builds" ] || { echo "builds dir missing: 2_secrets/src/builds"; return 1; }
  return 0
}
if r=$(check_engine "$ROOT"); then ok "2_secrets engine exists, is executable, offers sync, builds dir present"; else bad "$r"; fi

# mutation: a tree without the engine must be red
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/2_secrets/src/builds"
if check_engine "$T" >/dev/null; then bad "mutation (engine absent) not caught"; else ok "mutation: a tree without the engine is red"; fi
cp "$ROOT/2_secrets/src/engines/secrets.sh" "$T/s.sh" 2>/dev/null; mkdir -p "$T/2_secrets/src/engines"; cp "$T/s.sh" "$T/2_secrets/src/engines/secrets.sh"; chmod -x "$T/2_secrets/src/engines/secrets.sh"
if check_engine "$T" >/dev/null; then bad "mutation (not executable) not caught"; else ok "mutation: a non-executable engine is red"; fi

# the DAG's declared path, when the containers repo is present, names this very engine
DAG="$ROOT/a_solutions/infra-obs_dagu/src/dags/sync_secrets.yaml"
if [ -f "$DAG" ]; then
  grep -q 'ENGINE_REL: 2_secrets/src/engines/secrets.sh' "$DAG" && ok "sync_secrets.yaml ENGINE_REL is this engine" || bad "sync_secrets.yaml ENGINE_REL differs from 2_secrets/src/engines/secrets.sh"
else
  echo "  skip a_solutions not checked out: DAG path parity not checked"
fi
[ "$fail" -eq 0 ] && echo PASS || echo FAILED; exit "$fail"
