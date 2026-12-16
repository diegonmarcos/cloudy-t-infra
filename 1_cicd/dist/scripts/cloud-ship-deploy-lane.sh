#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/scripts/cloud-ship-deploy-lane.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# cloud-ship-deploy-lane.sh — which concurrency lane and which CI WireGuard identity a
# "Deploy → <vm>" job uses (#2144).
#
# Why: every deploy job used ONE group (ship-wg-runner) because the runner reaches the fleet
# over the wg-public bridge with ONE client identity (health-runner): two runners on the same
# WireGuard key evict each other at the hub. Deploys to different VMs can only run side by
# side when each lane has its OWN identity. config.json native.ci_transport declares them:
#
#   lanes.enabled        false until every lane's keypair is in the vault and its hub peer
#                        is deployed (home-manager ship); while false EVERY VM keeps the
#                        single-identity group, so a half-provisioned lane can never run
#   profiles.deploy-<vm> {client, key, vm}: that VM's lane identity (a wg-public client
#                        declared in cloudy-u-containers infra-net_wireguard-public/build.json)
#
# A VM gets its own lane only when lanes are enabled, the transport is the bridge and the VM
# has a profile; every other VM (gcp-proxy: no wg-public peer) stays in the shared group.
#
# Usage:  cloud-ship-deploy-lane.sh <config.json> <vm>
# Prints one JSON object: {"group":"ship-deploy-<vm>"|"ship-wg-runner","profile":"deploy-<vm>"|""}
# The shared group name is the one every other WG-holding workflow declares.
set -euo pipefail
CONFIG="${1:?usage: $0 <config.json> <vm>}"
VM="${2:?usage: $0 <config.json> <vm>}"
SHARED=ship-wg-runner
[ -f "$CONFIG" ] || { echo "::error::[deploy-lane] $CONFIG not found" >&2; exit 1; }
case "$VM" in *[!A-Za-z0-9_.-]*|"") echo "::error::[deploy-lane] unsafe vm name '$VM'" >&2; exit 1 ;; esac

jq -c --arg vm "$VM" --arg shared "$SHARED" '
  (.native.ci_transport // {}) as $t
  | ("deploy-" + $vm) as $p
  | if ($t.mode == "wg-public-bridge")
       and ($t.lanes.enabled == true)
       and (($t.profiles[$p].client // "") != "")
       and (($t.profiles[$p].key // "") != "")
    then {group: ("ship-deploy-" + $vm), profile: $p}
    else {group: $shared, profile: ""}
    end' "$CONFIG"
