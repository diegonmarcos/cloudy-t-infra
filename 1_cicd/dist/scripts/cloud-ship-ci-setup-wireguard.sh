#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/scripts/cloud-ship-ci-setup-wireguard.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# Setup WireGuard interface for GHA runner / cloud-builder
# Requires: WG_PRIVATE_KEY env var, wireguard-tools + iproute2 + jq installed
# Connects to hub at gcp-proxy via WireGuard mesh.
#
# Data-driven: all topology values (hub IP, hub pubkey, ports, subnet,
# client wg_ip) are read from cloud/config.json#native.wireguard.
# Hub VM IP read from vms[wg_hub].ip.
#
# Endpoint selection (Phase 4 hub-side NAT redirect on gcp-proxy):
#   primary  -> native.wireguard.port           (default udp/51820)
#   fallback -> native.wireguard.port_fallback  (default udp/443)
# Set WG_ENDPOINT_MODE=fallback in the runner env to use the fallback port
# (e.g. when the runner network blocks udp/51820).
set -e

# #2166: a job on an oci-apps-ship runner shares the HOST network of a mesh member, so wg0 is already up there (managed by
# home-manager). Bringing up a second identity would conflict with it and needs the retired CI key; use the host's mesh.
if [ -d /sys/class/net/wg0 ]; then
  echo "[wireguard] host already carries wg0 (self-hosted runner on a mesh member) - using the host mesh, no CI identity"
  exit 0
fi

if [ -z "${WG_PRIVATE_KEY:-}" ]; then
  # Exit 0 so the callers that legitimately run mesh-less keep working, but say
  # it at a volume GitHub renders. A plain echo here reads as a normal log line
  # and the step goes GREEN with no mesh, which is indistinguishable from
  # success until something downstream times out: ship-reconcile run
  # 35039148393 passed "WireGuard up", then every SSH probe timed out at 15s
  # against all four VMs, because the workflow had simply never passed the
  # secret. The annotation makes the skip visible in the run summary instead of
  # 200 lines down.
  echo "::warning::[wireguard] SKIPPED — WG_PRIVATE_KEY is empty, so wg0 was NOT brought up. Every mesh (10.0.0.x) address is unreachable from this job. If this job talks to a VM, pass WG_PRIVATE_KEY: \${{ secrets.WG_PRIVATE_KEY }} in its env."
  echo "[wireguard] Skipped (no WG_PRIVATE_KEY)"
  exit 0
fi

# Locate config.json — script may run from CI checkout or local dev
CONFIG_JSON="${CLOUD_CONFIG_JSON:-}"
if [ -z "$CONFIG_JSON" ]; then
  for candidate in \
    "${GITHUB_WORKSPACE:-}/config.json" \
    "$(git rev-parse --show-toplevel 2>/dev/null)/config.json" \
    "$(dirname "$0")/../../../../config.json"
  do
    [ -f "$candidate" ] && CONFIG_JSON="$candidate" && break
  done
fi
if [ ! -f "$CONFIG_JSON" ]; then
  echo "[wireguard] FATAL: cloud/config.json not found (set CLOUD_CONFIG_JSON)" >&2
  exit 1
fi
echo "[wireguard] Reading topology from $CONFIG_JSON"

# #2124: config.json native.ci_transport declares how CI reaches the VMs. In wg-public-bridge mode (the wg0
# hub was lost with gcp-proxy) hand over to the bridge whenever its client key is in the fetch-vault checkout;
# without the vault checkout fall through to the classic wg0 path below (which follows native.wireguard.wg_hub).
_CI_MODE=$(jq -r '.native.ci_transport.mode // "wg0"' "$CONFIG_JSON" 2>/dev/null || echo wg0)
if [ "$_CI_MODE" = "wg-public-bridge" ]; then
  _KEY_REL=$(jq -r '.native.ci_transport.key // empty' "$CONFIG_JSON")
  # #2517 the vault's Shared/ is becoming Secrets/
  _VD="${VAULT_DIR:-$HOME/git/cloud-vault}"; _SD=Shared; [ -d "$_VD/Secrets" ] && _SD=Secrets
  _KEY_REL=$(printf '%s' "$_KEY_REL" | sed "s#^Shared/#$_SD/#")
  if [ -n "$_KEY_REL" ] && { [ -f "$_VD/$_KEY_REL" ] || [ -f "$_VD/$_SD/Providers/$_KEY_REL" ]; }; then
    echo "[wireguard] native.ci_transport = wg-public-bridge → cloud-ship-ci-mesh-bridge.sh"
    for _b in "$(dirname "$0")/cloud-ship-ci-mesh-bridge.sh" "${GITHUB_WORKSPACE:-.}/1_cicd/src/scripts/cloud-ship-ci-mesh-bridge.sh"; do
      [ -f "$_b" ] && exec bash "$_b"
    done
    echo "[wireguard] bridge script not found — classic wg0 path"
  fi
  echo "[wireguard] native.ci_transport = wg-public-bridge but no vault checkout here — classic wg0 path"
fi
# The hand-written config.json carries no hub public key; the generated consolidated does (#2124: prefer it).
_CONS_JSON="$(dirname "$CONFIG_JSON")/1_cloud-configs/dist/_cloud-data-consolidated.json"

# #2166: config.json native.wireguard is a pointer to mesh.json now; the generated consolidated carries the mesh.
if [ -f "$_CONS_JSON" ] && jq -e '.native.wireguard.clients["gha-runner"]' "$_CONS_JSON" >/dev/null 2>&1; then
  WG=$(jq -c '.native.wireguard' "$_CONS_JSON")
else
  WG=$(jq -c '.native.wireguard' "$CONFIG_JSON")
fi
# Two schemas answer to CLOUD_CONFIG_JSON. The hand-written config.json calls
# the hub `wg_hub` but carries no vms[*].wg_public_key, so resolving the peer
# key from it always fails (which is why every caller wrapped this script in
# continue-on-error and silently ran mesh-less). The generated
# 1_cloud-configs/dist/_cloud-data-consolidated.json has the keys, endpoints and
# ports — it just spells the field `hub`. Accept both.
HUB_VM=$(echo "$WG" | jq -r '.wg_hub // .hub')
HUB_IP=$(jq -r --arg h "$HUB_VM" '.vms[$h].ip' "$CONFIG_JSON")
HUB_PUBKEY=$(jq -r --arg h "$HUB_VM" '.vms[$h].wg_public_key' "$CONFIG_JSON")
if { [ -z "$HUB_PUBKEY" ] || [ "$HUB_PUBKEY" = "null" ]; } && [ -f "$_CONS_JSON" ]; then
  HUB_PUBKEY=$(jq -r --arg h "$HUB_VM" '.vms[$h].wg_public_key // empty' "$_CONS_JSON")
fi
if [ -z "$HUB_PUBKEY" ] || [ "$HUB_PUBKEY" = "null" ]; then
  HUB_PUBKEY="${WG_HUB_PUBKEY:-}"
fi
if [ -z "$HUB_PUBKEY" ]; then
  echo "[wireguard] FATAL: hub public key not in config.json and WG_HUB_PUBKEY unset" >&2
  exit 1
fi
SUBNET=$(echo "$WG"   | jq -r '.subnet')
PORT_PRIMARY=$(echo "$WG"  | jq -r '.port')
PORT_FALLBACK=$(echo "$WG" | jq -r '.port_fallback // empty')
CLIENT_WG_IP=$(echo "$WG" | jq -r '.clients["gha-runner"].wg_ip')

MODE="${WG_ENDPOINT_MODE:-primary}"
if [ "$MODE" = "fallback" ]; then
  if [ -z "$PORT_FALLBACK" ]; then
    echo "[wireguard] FATAL: WG_ENDPOINT_MODE=fallback but native.wireguard.port_fallback not set in config.json" >&2
    exit 1
  fi
  HUB_PORT="$PORT_FALLBACK"
else
  HUB_PORT="$PORT_PRIMARY"
fi

# Install wireguard-tools if missing (idempotent — no-op on self-hosted runners where wg-quick exists).
if ! command -v wg-quick >/dev/null 2>&1 && command -v apt-get >/dev/null 2>&1; then
  echo "[wireguard] installing wireguard-tools"
  sudo apt-get update -qq && sudo apt-get install -y -qq wireguard-tools iproute2
fi

echo "[wireguard] Setting up WireGuard (mode=$MODE) -> $HUB_IP:$HUB_PORT"
umask 077
cat > /tmp/wg0.conf << WGEOF
[Interface]
PrivateKey = ${WG_PRIVATE_KEY}
Address = ${CLIENT_WG_IP}/24
# MTU MUST MATCH THE VMs. Do not delete, and do not "restore the default".
#
# Every VM pins MTU = 1380 (vm-pilot/src/modules/network/wireguard.nix:92,103).
# This config had NO MTU line, so wg-quick applied its default of 1420 — meaning
# every frame between 1381 and 1420 bytes sent by the runner was silently
# dropped by the far side, with no ICMP to trigger PMTU discovery (ICMP is
# filtered on these paths).
#
# The failure is vicious because it is PARTIAL: the TCP handshake is tiny and
# succeeds, so the port reads as open and the tunnel looks healthy — only the
# first big frame dies. For SSH that frame is the key exchange, so connections
# hang and then fail at SSH2_MSG_KEX_ECDH_REPLY. In CI that surfaced as
# "ssh: connect to host 10.0.0.4 port 22: Connection timed out" on the deploy's
# pre-flight, which reads like an unreachable host and is not one.
#
# Reproduced from a workstation on the same mesh, ControlPath=none so no
# multiplexed session could mask it (2026-08-12):
#   wg0 MTU 1420 -> fresh ssh FAILS at 20.6s, dies at KEX  (3/3 attempts)
#   wg0 MTU 1200 -> fresh ssh OK in 3.3s                   (2/2 attempts)
# Multiplexing is exactly why this hid for so long: an already-established
# ControlMaster keeps working, so interactive testing "proves" the host is
# reachable while every fresh connection the runner makes fails.
MTU = 1380

[Peer]
PublicKey = ${HUB_PUBKEY}
Endpoint = ${HUB_IP}:${HUB_PORT}
AllowedIPs = ${SUBNET}
PersistentKeepalive = 25
WGEOF

SUDO=""
command -v sudo >/dev/null 2>&1 && SUDO="sudo"
$SUDO mkdir -p /etc/wireguard
$SUDO cp /tmp/wg0.conf /etc/wireguard/wg0.conf
rm /tmp/wg0.conf
$SUDO wg-quick up wg0
HUB_WG_IP=$(echo "$WG" | jq -r --arg h "$HUB_VM" '.peers // [] | map(select(.name==$h))[0].wg_ip // "10.0.0.1"' "$CONFIG_JSON" 2>/dev/null || echo "10.0.0.1")
ping -c1 -W3 "$HUB_WG_IP" >/dev/null 2>&1 \
  && echo "[wireguard] Hub reachable ($HUB_WG_IP)" \
  || echo "[wireguard] Hub not reachable (may need time)"
