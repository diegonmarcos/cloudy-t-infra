#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/ci-mesh-bridge-profile.test.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2132: a CI job that needs the mesh with its OWN wg-public identity (cloud-me-pvt-data Security Recon sec-data)
# selects it with CI_TRANSPORT_PROFILE, declared in config.json native.ci_transport.profiles. Guards the bridge
# script (no network, no wg-quick: every case stops before the interface comes up) and the declarations:
#   P1 an undeclared profile is refused        P2 a declared profile whose CI secret is empty is refused, naming
#   P3 the refusal never prints a key          the env var and the vault file to mirror
#   P4 the profile client is a DIFFERENT identity than the shared ci_transport.client, and a declared wg-public client
#   P5 every profile has a key_env and a vault key file name derived from its client
#   P6 mutation: the real script with the profile branch removed no longer refuses (the guard is not vacuous)
# Usage: bash 9_others/test/ci-mesh-bridge-profile.test.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="$ROOT/1_cicd/src/scripts/cloud-ship-ci-mesh-bridge.sh"
CFG="$ROOT/config.json"
CONS="$ROOT/1_cloud-configs/dist/_cloud-data-consolidated.json"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "PASS $1"; }
bad() { fail=$((fail+1)); echo "FAIL $1"; }
[ -f "$SCRIPT" ] && [ -f "$CFG" ] || { echo "::error::bridge script or config.json missing - unrun, not passing"; exit 1; }

# fixture: only the bridge mode + a profile; the consolidated file only has to exist (checked after the key gate)
jq '{native:{ci_transport:{mode:"wg-public-bridge",client:"shared-client",key:"x/privatekey",profiles:{demo:{client:"demo-runner",key_env:"DEMO_WG_KEY"}}}}}' <<<'{}' > "$T/config.json"
echo '{}' > "$T/cons.json"
run() { env -i PATH="$PATH" HOME="$T" CLOUD_CONFIG_JSON="$T/config.json" CLOUD_CONSOLIDATED_JSON="$T/cons.json" "$@" bash "${S:-$SCRIPT}" 2>&1; }

out=$(run CI_TRANSPORT_PROFILE=nope); rc=$?
[ $rc -ne 0 ] && grep -q "not declared in native.ci_transport.profiles" <<<"$out" && ok "P1 undeclared profile refused" || bad "P1 (rc=$rc) $out"
out=$(run CI_TRANSPORT_PROFILE=demo DEMO_WG_KEY=); rc=$?
[ $rc -ne 0 ] && grep -q "DEMO_WG_KEY" <<<"$out" && grep -q "demo-runner-public/privatekey" <<<"$out" && ok "P2 empty CI secret refused, names env var and vault file" || bad "P2 (rc=$rc) $out"
SECRET="AAAAsecretvalue0123456789abcdefghijklmnopqrs="
out=$(run CI_TRANSPORT_PROFILE=demo DEMO_WG_KEY="$SECRET" CLOUD_CONSOLIDATED_JSON="$T/none.json"); rc=$?
! grep -q "$SECRET" <<<"$out" && grep -q "consolidated not found" <<<"$out" && ok "P3 key is never printed; profile mode skips the vault lookup" || bad "P3 (rc=$rc) $out"

sc=$(jq -r '.native.ci_transport.client' "$CFG")
n=$(jq '.native.ci_transport.profiles | del(._doc) | length' "$CFG")
[ "$n" -ge 1 ] && ok "P4a $n profile(s) declared" || bad "P4a no profile declared"
while IFS=$'\t' read -r name client keyenv; do
  [ "$client" != "$sc" ] && ok "P4b profile $name has its own identity ($client != shared $sc)" || bad "P4b profile $name reuses the shared identity $sc"
  [ -n "$keyenv" ] && [[ "$keyenv" =~ ^[A-Z][A-Z0-9_]+$ ]] && ok "P5 profile $name key source $keyenv (key_env CI secret, or VAULT_FILE = a vault path, #2144 lanes)" || bad "P5 profile $name key_env missing/invalid"
  # #2166: a profile whose client is RETIRED in mesh.json is not rendered into the hubs; that is only allowed while
  # the lanes stay off (test_mesh_sot.sh fails if lanes.enabled is true with a retired profile client)
  _ret=$(jq -r --arg c "$client" '[.entries[] | select((.id == $c) and .status == "retired")] | length' "$(dirname "$CFG")/mesh.json" 2>/dev/null || echo 0)
  if [ "${_ret:-0}" -gt 0 ] && [ "$(jq -r '.native.ci_transport.lanes.enabled' "$CFG")" = "false" ]; then
    ok "P4c profile client $client is retired in mesh.json and the lanes are off (not rendered, by design)"
  elif [ -f "$CONS" ]; then
    jq -e --arg c "$client" '.native.wireguard_public.clients[$c].wg_ip' "$CONS" >/dev/null 2>&1 \
      && ok "P4c profile client $client is a declared wg-public client (consolidated)" || bad "P4c profile client $client not in the consolidated wg-public clients (gen-configs pending?)"
  fi
done < <(jq -r '.native.ci_transport.profiles | del(._doc) | to_entries[] | [.key,.value.client,(.value.key_env // (.value.key | if . == null then "" else "VAULT_FILE" end))] | @tsv' "$CFG")

# P6 mutation: drop the profile gate from a copy; P1 must then NOT be refused for the right reason
sed 's/^if \[ -n "\$PROFILE" \]; then$/if false; then/' "$SCRIPT" > "$T/mut.sh"
S="$T/mut.sh" out=$(S="$T/mut.sh" run CI_TRANSPORT_PROFILE=nope); 
grep -q "not declared in native.ci_transport.profiles" <<<"$out" && bad "P6 mutation not caught" || ok "P6 mutation (profile branch removed) is caught by P1"

echo "ci-mesh-bridge-profile: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
