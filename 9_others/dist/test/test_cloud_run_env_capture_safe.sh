#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_cloud_run_env_capture_safe.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2066: cloud-run-env-capture.yml moves one live plaintext Cloud Run env value into the vault. Proves, statically,
# the safety properties that keep the value out of logs and uploads: masked before any later use, never echoed or
# put on a command line, input names refused unless [A-Za-z0-9_.-], the plaintext scratch files shredded, the
# encrypted file checked for sops metadata and for the plaintext, and only out/ (encrypted) uploaded.
set -eo pipefail
REPO_ROOT="$(_d="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; while [ "$_d" != "/" ] && [ ! -e "$_d/.git" ]; do _d="$(dirname "$_d")"; done; printf '%s' "$_d")"
WF="$REPO_ROOT/1_cicd/src/cicd/cloud-run-env-capture.yml"
fail=0; chk() { if eval "$2"; then echo "  ok  $1"; else echo "  FAIL $1"; fail=1; fi; }
chk "workflow exists" '[ -f "$WF" ]'
chk "value masked" 'grep -q "::add-mask::\$VAL" "$WF"'
chk "mask comes right after the capture" '[ "$(grep -n "VAL=\"\$(jq" "$WF" | cut -d: -f1)" -lt "$(grep -n "::add-mask::" "$WF" | cut -d: -f1)" ] && [ "$(( $(grep -n "::add-mask::" "$WF" | cut -d: -f1) - $(grep -n "VAL=\"\$(jq" "$WF" | cut -d: -f1) ))" -le 3 ]'
chk "value never echoed or printed" '! grep -nE "(echo|printf)[^|]*\"?\\\$VAL\"?[^|]*(\$|>)" "$WF" | grep -v "add-mask" | grep -v "wc -c" | grep -q .'
chk "odd names refused" 'grep -q "\*\[!A-Za-z0-9_.-\]\*) echo \"::error::refusing odd name\"" "$WF"'
chk "plaintext files shredded" '[ "$(grep -c "shred -u pl/" "$WF")" -ge 2 ]'
chk "sops metadata asserted" 'grep -q "grep -q '"'"'^sops:'"'"' out/secrets.yaml" "$WF"'
chk "plaintext absence asserted" 'grep -q "grep -qF \"\$VAL\" out/secrets.yaml" "$WF"'
chk "only out/ uploaded" '[ "$(grep -A3 "upload-artifact" "$WF" | grep -c "path: out/")" -eq 1 ]'
chk "workflow is dispatch-only" '! grep -qE "^\s+(push|pull_request|schedule):" "$WF"'
exit "$fail"
