#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_host_channels.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# Test (#2201): per-host channels come from the DECLARED mesh peers, never a hand list.
#  - derive forwards every non-retired native.mesh_peers peer (mesh.json) to chat-mattermost (build-mattermost.json#mesh_peers)
#  - the OS hostnames Cloud Chat maps to a peer (alert_routing.hosts.aliases) match c_vps terraform.json (vnic_display_name of
#    each instance) and the mesh.json vm_id of that instance (needs the containers repo at a_solutions; skipped without it)
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
exec python3 -I - "$ROOT" <<'PY'
import json, os, re, sys
root = sys.argv[1]; fails = []
def check(n, c):
    print(("  ok   " if c else "  FAIL ") + n)
    if not c: fails.append(n)
src = open(f"{root}/1_cloud-configs/src/derive/cloud-data-config-derive.ts").read()
check("derive forwards non-retired mesh peers to chat-mattermost", "meshPeersForMattermost" in src and 'p.status !== "retired"' in src and "mesh_peers: meshPeersForMattermost" in src)
mesh = json.load(open(f"{root}/mesh.json"))["entries"]
live = [e["id"] for e in mesh if e["status"] != "retired"]
check("mesh.json declares peers beyond the VMs (phones, desktops, gadgets) for host channels", {e["class"] for e in mesh if e["status"] != "retired"} >= {"vm", "device"} and len(live) >= 8)
tf = json.load(open(f"{root}/c_vps/vps_oci/src/terraform.json"))["instances"]
host_to_peer = {}
for i in tf:
    peer = next((e["id"] for e in mesh if e.get("vm_id") == i["display_name"]), None)
    if peer: host_to_peer[i["vnic_display_name"]] = peer
check("every OCI instance maps hostname -> a declared peer (" + ", ".join(f"{k}={v}" for k, v in sorted(host_to_peer.items())) + ")", len(host_to_peer) == len(tf) and all(v in live for v in host_to_peer.values()))
chat = f"{root}/a_solutions/user-comm_chat-mattermost/build.json"
if os.path.exists(chat):
    al = json.load(open(chat))["alert_routing"]["hosts"]["aliases"]
    check("Cloud Chat host_aliases equal the terraform hostnames -> peers", al == host_to_peer)
else:
    print("  skip a_solutions not checked out: alias parity not checked")
sys.exit(1 if fails else 0)
PY
