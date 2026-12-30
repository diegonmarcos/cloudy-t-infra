#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_build_gha_hosts.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# Every deploy target in build-gha.json has an address, and every service there maps to one.
# Ship 52706398003: gcp-proxy (standby since #2124, no mesh address) was still a target, so
# "Deploy → gcp-proxy" died on "Could not resolve hostname null". A standby VM is listed under
# standby_vms, never under vms, so no Build or Deploy leg is scheduled for it.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
GHA="$ROOT/1_cloud-configs/dist/build-gha.json"
CONS="$ROOT/1_cloud-configs/dist/_cloud-data-consolidated.json"
pass=0; fail=0
ck() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "  ok   $1"; else fail=$((fail+1)); echo "  FAIL $1: expected '$3', got '$2'"; fi; }

noaddr() { jq -r '[.vms | to_entries[] | select((.value.wg_ip // .value.host // "") == "") | .key] | join(" ")' "$1"; }
orphan() { jq -r '.vms as $v | [.services | to_entries[] | select($v[.value.vm] == null) | .key] | join(" ")' "$1"; }

ck "every VM in build-gha.json resolves to a host" "$(noaddr "$GHA")" ""
ck "every service maps to a deploy target"          "$(orphan "$GHA")" ""
ck "no standby VM is a deploy target" \
  "$(jq -r --slurpfile g "$GHA" '[.vms[] | select(.wg_role == "standby") | .ssh_alias | select($g[0].vms[.] != null)] | join(" ")' "$CONS")" ""

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
jq '.vms["gcp-proxy"] = {user:"diego", wg_ip:null}' "$GHA" > "$T/mutant.json"
ck "mutant: gcp-proxy with no address is caught" "$(noaddr "$T/mutant.json")" "gcp-proxy"
jq '.services.x = {dir:"x", vm:"gcp-proxy"}' "$GHA" > "$T/mutant2.json"
ck "mutant: a service on a non-target is caught" "$(orphan "$T/mutant2.json")" "x"

echo "test_build_gha_hosts: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
