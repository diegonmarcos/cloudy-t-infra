#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_goose_has_cgc.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# ╔══════════════════════════════════════════════════════════════════╗
# ║ goose config has cgc — static YAML assertions                    ║
# ║                                                                  ║
# ║ Proves:                                                          ║
# ║   A) goose-config.yaml references cloud-cgc-pub-mcp MCP endpoint    ║
# ║   B) goose-config.yaml sets provider base at 127.0.0.1:3217     ║
# ║                                                                  ║
# ║ Usage: bash 9_others/test/test_goose_has_cgc.sh           ║
# ╚══════════════════════════════════════════════════════════════════╝
set -eo pipefail

# Repo root by upward search, not a fixed ../../.. — this file exists at BOTH
# 9_others/test/ and 1_cicd/dist/test/ (generated), which sit at
# different depths, so one literal count is wrong for one of the two copies.
REPO_ROOT="$(_d="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; while [ "$_d" != "/" ] && [ ! -e "$_d/.git" ]; do _d="$(dirname "$_d")"; done; printf '%s' "$_d")"
CONFIG="$REPO_ROOT/a_solutions/user-ai_cloudy-ai-agents-api/src/code/configs/goose-config.yaml"

FAIL=0
pass() { printf "  ✓ %s\n" "$1"; }
fail() { printf "  ✗ %s\n" "$1" >&2; FAIL=1; }

echo "── A: cloud-cgc-pub-mcp endpoint in goose config ──"
if grep -q 'http://10.0.0.6:3105/mcp' "$CONFIG"; then
    pass "goose-config.yaml contains cloud-cgc-pub-mcp URI http://10.0.0.6:3105/mcp"
else
    fail "goose-config.yaml missing cloud-cgc-pub-mcp URI http://10.0.0.6:3105/mcp"
fi

echo ""
echo "── B: provider base is NOT pinned in the config; compose exports it from the app port 3217 ──"
# The container moved its bind from 127.0.0.1 to the WG IP, so a host pinned in
# goose-config.yaml (http://127.0.0.1:3217) went dead (see the header of that
# file). The invariant is now: no pinned OPENAI_HOST, and compose.nix builds it
# from the declared app port, which build.json declares as 3217.
COMPOSE="$(dirname "$CONFIG")/../../compose.nix"
BUILD_JSON="$(dirname "$CONFIG")/../../../build.json"
if grep -Eq '^[[:space:]]*OPENAI_HOST[[:space:]]*:' "$CONFIG"; then
    fail "goose-config.yaml pins OPENAI_HOST (must come from compose.nix)"
elif ! grep -Eq 'OPENAI_HOST[[:space:]]*=[[:space:]]*"http://\$\{.*\}:\$\{toString \(ports\.app' "$COMPOSE"; then
    fail "compose.nix does not export OPENAI_HOST from ports.app"
elif ! jq -e '.ports.app == 3217' "$BUILD_JSON" >/dev/null 2>&1; then
    fail "build.json: ports.app is not 3217"
else
    pass "OPENAI_HOST unpinned in goose-config.yaml, exported by compose.nix from ports.app (3217)"
fi

echo ""
if [ "$FAIL" -eq 0 ]; then
    echo "══════════════════════════════════════════════"
    echo "goose config has cgc: PASS"
    echo "══════════════════════════════════════════════"
    exit 0
else
    echo "══════════════════════════════════════════════"
    echo "goose config has cgc: FAIL"
    echo "══════════════════════════════════════════════"
    exit 1
fi
