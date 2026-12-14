#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_sops_gen_value_length.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2066: sops-create generated only `openssl rand -hex 32` (64 characters). agy's oauth2-proxy accepts a cookie
# secret of exactly 16, 24 or 32 bytes, so that value would have stopped agy from starting. Proves the generator
# emits exactly the requested length (hex only), refuses any other length, keeps 64 as the default, and that
# sops-create.yml passes its `length` input to it (and checks the script out).
set -eo pipefail
REPO_ROOT="$(_d="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; while [ "$_d" != "/" ] && [ ! -e "$_d/.git" ]; do _d="$(dirname "$_d")"; done; printf '%s' "$_d")"
GEN="$REPO_ROOT/1_cicd/src/scripts/sops-gen-value.sh"
WF="$REPO_ROOT/1_cicd/src/cicd/sops-create.yml"
fail=0; ok() { echo "  ok  $1"; }; bad() { echo "  FAIL $1"; fail=1; }

for n in 16 24 32 64; do
  v="$(sh "$GEN" "$n")"
  if [ "${#v}" -eq "$n" ] && [[ "$v" =~ ^[0-9a-f]+$ ]]; then ok "length $n"; else bad "length $n gave ${#v} characters"; fi
done
v="$(sh "$GEN")"; [ "${#v}" -eq 64 ] && ok "default 64" || bad "default gave ${#v}"
a="$(sh "$GEN" 32)"; b="$(sh "$GEN" 32)"; [ "$a" != "$b" ] && ok "values differ" || bad "two runs gave the same value"
for n in 20 48 128 0 abc "" "32;x"; do
  if [ -z "$n" ]; then continue; fi
  if sh "$GEN" "$n" >/dev/null 2>&1; then bad "accepted length '$n'"; else ok "refuses '$n'"; fi
done
grep -q 'sops-gen-value.sh "${T_LENGTH:-64}"' "$WF" && ok "workflow calls the generator with its length input" || bad "workflow does not call the generator with length"
grep -q 'T_LENGTH: ${{ inputs.length }}' "$WF" && ok "workflow maps inputs.length" || bad "workflow does not map inputs.length"
grep -q '1_cicd/src/scripts/sops-gen-value.sh$' "$WF" && ok "workflow sparse-checks the generator out" || bad "generator not in sparse-checkout"
! grep -q 'VAL="$(openssl rand' "$WF" && ok "no fixed-length generator left inline" || bad "inline fixed-length generator still present"
exit "$fail"
