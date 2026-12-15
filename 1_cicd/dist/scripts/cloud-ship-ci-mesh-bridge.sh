#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/scripts/cloud-ship-ci-mesh-bridge.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# cloud-ship-ci-mesh-bridge.sh — bring the GHA runner onto the fleet for a deploy
# WITHOUT the wg0 hub (#2124).
#
# Why: every deploy SSHes to a VM's wg0 address (10.0.0.x). The runner reached
# those through the wg0 hub, and the cloud-builder image hardcodes that hub
# (gcp-proxy 35.226.147.64). With the hub gone no deploy reaches any VM.
# The wg-public mesh (10.1.0.0/24) has its own hub on oci-analytics and every
# VM is a wg-public peer whose host firewall accepts everything on wg-public
# (vm-pilot sshd-hardening.nix wgPublicRules), so the runner can reach every VM
# through it with the declared `health-runner` wg-public identity.
#
# How: the runner brings up an interface NAMED wg0 (the builder scripts test
# `ip link show wg0` to pick the wg_ip) that is really a wg-public client, routes
# the wg0 subnet into it and DNATs each VM's wg0 address to the same VM's
# wg-public address. The cloud-builder container runs with network_mode: host,
# so its ssh to 10.0.0.6:22 leaves as 10.1.0.4:22 over wg-public. No builder
# image change, no new credential, no OCI security-list change.
#
# Declared by config.json native.ci_transport:
#   mode    "wg-public-bridge" → this bridge; "wg0" → the classic hub path
#           (cloud-ship-ci-setup-wireguard.sh, data-driven from config.json)
#   client  wg-public client name whose wg_ip the runner takes (health-runner)
#   key     vault-relative path of that client's private key (read from the
#           fetch-vault checkout, never printed)
# Topology (hub pubkey/endpoint, client ip, wg0 ↔ wg-public address pairs) comes
# from 1_cloud-configs/dist/_cloud-data-consolidated.json.
#
# Output (GITHUB_OUTPUT when set): builder_wg=off in bridge mode, so the caller
# passes an EMPTY WG_PRIVATE_KEY to the cloud-builder (its own hardcoded wg0
# block must not run), builder_wg=on in wg0 mode.
set -euo pipefail

ROOT="${CLOUD_ROOT:-${GITHUB_WORKSPACE:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}}"
CONFIG_JSON="${CLOUD_CONFIG_JSON:-$ROOT/config.json}"
CONS="${CLOUD_CONSOLIDATED_JSON:-$ROOT/1_cloud-configs/dist/_cloud-data-consolidated.json}"
VAULT_DIR="${VAULT_DIR:-$HOME/git/cloud-vault}"
IFACE=wg0

out() { [ -n "${GITHUB_OUTPUT:-}" ] && echo "$1" >> "$GITHUB_OUTPUT"; echo "[mesh-bridge] output $1"; }

[ -f "$CONFIG_JSON" ] || { echo "::error::[mesh-bridge] config.json not found at $CONFIG_JSON"; exit 1; }
MODE=$(jq -r '.native.ci_transport.mode // "wg0"' "$CONFIG_JSON")
echo "[mesh-bridge] declared transport: $MODE"

if [ "$MODE" = "wg0" ]; then
  out builder_wg=on
  exit 0
fi
if [ "$MODE" != "wg-public-bridge" ]; then
  echo "::error::[mesh-bridge] unknown native.ci_transport.mode '$MODE'"; exit 1
fi

[ -f "$CONS" ] || { echo "::error::[mesh-bridge] consolidated not found at $CONS"; exit 1; }
CLIENT=$(jq -r '.native.ci_transport.client' "$CONFIG_JSON")
KEY_REL=$(jq -r '.native.ci_transport.key' "$CONFIG_JSON")
KEY_FILE=""
for c in "$VAULT_DIR/$KEY_REL" "$VAULT_DIR/Shared/Providers/$KEY_REL"; do
  [ -f "$c" ] && { KEY_FILE="$c"; break; }
done
[ -n "$KEY_FILE" ] || { echo "::error::[mesh-bridge] private key for wg-public client '$CLIENT' not in the vault checkout ($KEY_REL). Run the fetch-vault action first."; exit 1; }

WGP='.native.wireguard_public'
HUB_PUB=$(jq -r "$WGP.peers[] | select(.role==\"hub\") | .wg_public_key // empty" "$CONS")
HUB_EP=$(jq -r "$WGP.peers[] | select(.role==\"hub\") | .endpoint // empty" "$CONS")
HUB_IP=$(jq -r "$WGP.peers[] | select(.role==\"hub\") | .wg_ip // empty" "$CONS")
WGP_SUBNET=$(jq -r "$WGP.subnet" "$CONS")
CLIENT_IP=$(jq -r --arg c "$CLIENT" "$WGP.clients[\$c].wg_ip // empty" "$CONS")
WG0_SUBNET=$(jq -r '.native.wireguard.subnet' "$CONS")
for v in HUB_PUB HUB_EP HUB_IP WGP_SUBNET CLIENT_IP WG0_SUBNET; do
  [ -n "${!v}" ] && [ "${!v}" != "null" ] || { echo "::error::[mesh-bridge] $v missing in $CONS"; exit 1; }
done

# wg0 address → wg-public address, paired by VM name (every VM is a peer of both meshes).
PAIRS=$(jq -r '
  (.native.wireguard_public.peers | map({key: .name, value: .wg_ip}) | from_entries) as $p
  | .native.wireguard.peers[]
  | select((.role // "spoke") != "standby")
  | select($p[.name] != null)
  | "\(.name) \(.wg_ip) \($p[.name])"' "$CONS")
# The wg0 hub's extra address (hub_address, e.g. 10.0.0.1) maps to the hub VM's wg-public address too.
HUB_ADDR=$(jq -r '.native.wireguard.hub_address // empty' "$CONS")
HUB0_NAME=$(jq -r '.native.wireguard.peers[] | select(.role=="hub") | .name' "$CONS" | head -1)
if [ -n "$HUB_ADDR" ] && [ -n "$HUB0_NAME" ]; then
  HUB0_WGP=$(jq -r --arg n "$HUB0_NAME" '.native.wireguard_public.peers[] | select(.name==$n) | .wg_ip' "$CONS")
  [ -n "$HUB0_WGP" ] && PAIRS=$(printf '%s\n%s-hub %s %s\n' "$PAIRS" "$HUB0_NAME" "$HUB_ADDR" "$HUB0_WGP")
fi
echo "[mesh-bridge] wg0 → wg-public pairs:"; echo "$PAIRS" | sed 's/^/  /'

SUDO=""; [ "$(id -u)" = 0 ] || SUDO=sudo
if ! command -v wg-quick >/dev/null 2>&1 && command -v apt-get >/dev/null 2>&1; then
  $SUDO apt-get update -qq && $SUDO apt-get install -y -qq wireguard-tools iproute2 >/dev/null
fi

POSTUP="ip route replace $WG0_SUBNET dev %i"
POSTDOWN="ip route del $WG0_SUBNET dev %i || true"
while read -r name a b; do
  [ -n "$a" ] || continue
  POSTUP="$POSTUP; iptables -t nat -A OUTPUT -d $a/32 -j DNAT --to-destination $b"
  POSTDOWN="$POSTDOWN; iptables -t nat -D OUTPUT -d $a/32 -j DNAT --to-destination $b || true"
done <<< "$PAIRS"

( umask 077
  {
    echo "[Interface]"
    printf 'PrivateKey = %s\n' "$(tr -d '[:space:]' < "$KEY_FILE")"
    echo "Address = $CLIENT_IP/24"
    echo "MTU = 1380"
    echo "PostUp = $POSTUP"
    echo "PostDown = $POSTDOWN"
    echo
    echo "[Peer]"
    echo "PublicKey = $HUB_PUB"
    echo "Endpoint = $HUB_EP"
    echo "AllowedIPs = $WGP_SUBNET"
    echo "PersistentKeepalive = 25"
  } > /tmp/mesh-bridge.conf )
$SUDO mkdir -p /etc/wireguard
$SUDO cp /tmp/mesh-bridge.conf /etc/wireguard/$IFACE.conf
rm -f /tmp/mesh-bridge.conf
$SUDO wg-quick up $IFACE
echo "[mesh-bridge] $IFACE up as wg-public client $CLIENT ($CLIENT_IP) via hub $HUB_EP"

# Prime the handshake (ephemeral NAT'd client: the hub cannot reach us first).
ping -c 3 -W 2 "$HUB_IP" >/dev/null 2>&1 && echo "[mesh-bridge] wg-public hub $HUB_IP answers" \
  || echo "::warning::[mesh-bridge] wg-public hub $HUB_IP did not answer ping (ICMP may be filtered)"
while read -r name a b; do
  [ -n "$a" ] || continue
  if timeout 6 bash -c "exec 3<>/dev/tcp/$a/22" 2>/dev/null; then
    echo "[mesh-bridge] $name $a (→ $b) :22 open"
  else
    echo "::warning::[mesh-bridge] $name $a (→ $b) :22 not reachable"
  fi
done <<< "$PAIRS"
out builder_wg=off
