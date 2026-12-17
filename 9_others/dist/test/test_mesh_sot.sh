#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_mesh_sot.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2166: mesh.json is the single WireGuard membership declaration. This guard runs the structural checks
# (mesh-sot-check.mjs) on the real tree and then proves each one bites: a mutated COPY of the tree must go red
# for every rule (duplicate key, duplicate IP, bad class, unknown status, range, orphan entry, key drift in the
# consolidated output, dist drift, un-pointed config.json, stale mirror).
# Usage: bash 9_others/test/test_mesh_sot.sh
set -eu
ROOT="$(cd "$(dirname "$0")" && pwd)"
while [ ! -f "$ROOT/mesh.json" ] && [ "$ROOT" != "/" ]; do ROOT="$(dirname "$ROOT")"; done
CHK="$ROOT/9_others/test/mesh-sot-check.mjs"
pass=0; fail=0
ok() { pass=$((pass+1)); echo "  ok   $1"; }
ko() { fail=$((fail+1)); echo "  FAIL $1"; }

# vault dir (CI has it, local usually not); the Cloud C3 mirror is checked by the C3 repo's own copy of this check
VAULT="${VAULT_WG_DIR:-$HOME/git/cloud-vault/A0_keys/providers/wireguard}"
[ -d "$VAULT" ] || VAULT=""
if node "$CHK" "$ROOT" "$VAULT"; then ok "real tree passes every mesh.json guard"; else ko "real tree violates a mesh.json guard"; fi

W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
mkdir -p "$W/base/1_cloud-configs/dist" "$W/base/1_cloud-configs/src/derive"
cp "$ROOT/mesh.json" "$ROOT/config.json" "$W/base/"
cp "$ROOT/1_cloud-configs/dist/_cloud-data-consolidated.json" "$ROOT/1_cloud-configs/dist/mesh-peers.json" "$ROOT/1_cloud-configs/dist/mesh-snapshot.json" "$W/base/1_cloud-configs/dist/"
cp "$ROOT/1_cloud-configs/src/derive/mesh-decl.mjs" "$ROOT/1_cloud-configs/src/derive/derive-mesh-peers.mjs" "$W/base/1_cloud-configs/src/derive/"

mutant() { # name, python-expression body operating on d (mesh.json dict) -> must make the checker exit 1
  local name="$1" body="$2" target="${3:-mesh}"
  rm -rf "$W/m"; cp -r "$W/base" "$W/m"
  python3 -I - "$W/m" "$target" "$body" <<'PY'
import sys, json
root, target, body = sys.argv[1], sys.argv[2], sys.argv[3]
f = {"mesh": "/mesh.json", "cfg": "/config.json", "cons": "/1_cloud-configs/dist/_cloud-data-consolidated.json", "dist": "/1_cloud-configs/dist/mesh-peers.json", "snap": "/1_cloud-configs/dist/mesh-snapshot.json"}[target]
d = json.load(open(root + f)); exec(body, {"d": d, "E": {e["id"]: e for e in d.get("entries", [])}})
json.dump(d, open(root + f, "w"), indent=2)
PY
  if node "$CHK" "$W/m" >/dev/null 2>&1; then ko "mutation not caught: $name"; else ok "caught: $name"; fi
}
mutant "open enrollment wording"     'd["_doc_x"] = "wg-public is open-enrollment"'
mutant "retired entry still a member"  'd["meshes"]["wg-public"]["members"].append("termux-share")'
mutant "retired key still rendered"    'd["native"]["wireguard_public"]["clients"]["termux-share"] = {"wg_ip": "10.1.0.10", "wg_public_key": "A"*43 + "="}' cons
mutant "lanes enabled with a retired profile client" 'd["native"]["ci_transport"]["lanes"]["enabled"] = True' cfg
mutant "snapshot lists a non-member as a spoke" 'd["nodes"].append({"name": "vast-RTX-p_0", "role": "spoke", "alias": "vast-ollama", "wg_ip": ""})' snap
mutant "snapshot lists the standby as a spoke" 'd["nodes"].append({"name": "gcp-E2-f_0", "role": "spoke", "alias": "gcp-proxy", "wg_ip": "10.0.0.1"})' snap
mutant "snapshot hub is the standby" '[n.__setitem__("role", "hub") for n in d["nodes"] if n["alias"] == "oci-mail"]' snap
mutant "an entry takes the hub address" 'E["gcp-proxy"]["wg0"]["wg_ip"] = "10.0.0.1"'
mutant "an ssh alias points at the hub address" 'd["_home_manager"]["ssh_config"].append({"host": "gcp-proxy", "hostname": "10.0.0.1"})' cons
mutant "a standby member keeps an ssh alias" 'd["_home_manager"]["ssh_config"].append({"host": "gcp-proxy", "hostname": "35.226.147.64"})' cons
mutant "duplicate public key"        'E["termux"]["wg0"]["wg_public_key"] = E["samsung-a37"]["wg0"]["wg_public_key"]'
mutant "duplicate IP"                'E["termux"]["wg0"]["wg_ip"] = E["samsung-a37"]["wg0"]["wg_ip"]'
mutant "class outside hub/vm/device" 'E["termux"]["class"] = "service"'
mutant "unknown status"              'E["termux"]["status"] = "maybe"'
mutant "address in the CI range"     'E["termux"]["wg0"]["wg_ip"] = "10.0.0.150"'
mutant "address outside the subnet"  'E["termux"]["wg0"]["wg_ip"] = "192.168.1.9"'
mutant "entry not in members"        'E["termux"]["wg0"]; d["meshes"]["wg0"]["members"].remove("termux")'
mutant "member without a block"      'd["meshes"]["wg0"]["members"].append("ghost")'
mutant "undeclared key in consolidated" 'd["native"]["wireguard"]["clients"]["intruder"] = {"wg_ip": "10.0.0.99", "wg_public_key": "A"*43 + "="}' cons
mutant "consolidated key drift"      'd["native"]["wireguard"]["peers"][0]["wg_public_key"] = "B"*43 + "="' cons
mutant "consolidated native.mesh_peers drift" 'd["native"]["mesh_peers"]["groups"]["device"].append("x")' cons
mutant "dist/mesh-peers.json drift"  'd["groups"]["device"].append("x")' dist
mutant "config.json declares peers again" 'd["native"]["wireguard"]["peers"] = ["x"]' cfg
mutant "two active hubs"             'E["oci-apps"]["class"] = "hub"'
mutant "vm without vm_id"            'del E["oci-apps"]["vm_id"]'
rm -rf "$W/m"; cp -r "$W/base" "$W/m"; mkdir -p "$W/m/b_infra/_shared"; echo "{}" > "$W/m/b_infra/_shared/wireguard.nix"
if node "$CHK" "$W/m" >/dev/null 2>&1; then ko "mutation not caught: second generator returns"; else ok "caught: second generator returns"; fi
rm -rf "$W/m"; cp -r "$W/base" "$W/m"; mkdir -p "$W/m/b_infra/x"; echo "import ../_shared/wireguard.nix" > "$W/m/b_infra/x/a.nix"
if node "$CHK" "$W/m" >/dev/null 2>&1; then ko "mutation not caught: import of the archived generator"; else ok "caught: import of the archived generator"; fi
echo "mesh-sot: $pass ok, $fail failed"; [ "$fail" -eq 0 ]
