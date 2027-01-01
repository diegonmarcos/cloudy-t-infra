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
#   profiles.<name> {client, key_env}: a job with its OWN wg-public identity (#2132, the
#           cloud-me-pvt-data sec-data recon). CI_TRANSPORT_PROFILE=<name> selects it; the
#           client is that profile's, and the private key comes from the environment
#           variable named by key_env (a CI secret mirrored from the vault file, never
#           printed, never an argument). Two concurrent jobs must never share one identity.
#           #2144: a profile that names `key` (vault-relative path, read from the fetch-vault
#           checkout like the shared key) instead of key_env, and `vm` (its one target VM), is a
#           per-VM DEPLOY LANE (profiles.deploy-<vm>; Ship sets CI_TRANSPORT_PROFILE from its
#           matrix when native.ci_transport.lanes.enabled). A lane reaches only its target:
#           client AllowedIPs = hub /32 + the target's wg-public /32 (the hub VM itself is only
#           reachable through a spoke forward, so a lane that targets the hub also lists the
#           spokes' /32), and only the target's wg0 address is DNATed. That is what lets deploys
#           to different VMs run side by side: each lane has its own WireGuard key.
# Topology (hub pubkey/endpoint, client ip, wg0 ↔ wg-public address pairs) comes
# from 1_cloud-configs/dist/_cloud-data-consolidated.json.
# MESH_BRIDGE_RENDER_ONLY=<file> writes the rendered interface config there and stops before
# any network or root action (the testers' seam).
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
PROFILE="${CI_TRANSPORT_PROFILE:-}"
KEY_ENV=""
TARGET_VM=""
# #2517 the vault's Shared/ is becoming Secrets/: declared Shared/ key paths are read from whichever the checkout has.
SD=Shared; [ -d "$VAULT_DIR/Secrets" ] && SD=Secrets
if [ -n "$PROFILE" ]; then
  jq -e --arg p "$PROFILE" '.native.ci_transport.profiles[$p].client' "$CONFIG_JSON" >/dev/null 2>&1 \
    || { echo "::error::[mesh-bridge] CI_TRANSPORT_PROFILE '$PROFILE' is not declared in native.ci_transport.profiles"; exit 1; }
  MODE=wg-public-bridge   # a profile is a wg-public identity by definition
  KEY_ENV=$(jq -r --arg p "$PROFILE" '.native.ci_transport.profiles[$p].key_env // empty' "$CONFIG_JSON")
fi
echo "[mesh-bridge] declared transport: $MODE${PROFILE:+ (profile $PROFILE)}"

if [ "$MODE" = "wg0" ]; then
  out builder_wg=on
  exit 0
fi
if [ "$MODE" != "wg-public-bridge" ]; then
  echo "::error::[mesh-bridge] unknown native.ci_transport.mode '$MODE'"; exit 1
fi

[ -f "$CONS" ] || { echo "::error::[mesh-bridge] consolidated not found at $CONS"; exit 1; }
if [ -n "$PROFILE" ]; then
  CLIENT=$(jq -r --arg p "$PROFILE" '.native.ci_transport.profiles[$p].client' "$CONFIG_JSON")
  TARGET_VM=$(jq -r --arg p "$PROFILE" '.native.ci_transport.profiles[$p].vm // empty' "$CONFIG_JSON")
  PKEY_REL=$(jq -r --arg p "$PROFILE" '.native.ci_transport.profiles[$p].key // empty' "$CONFIG_JSON")
  PKEY_REL="${PKEY_REL/#Shared\//$SD/}"
  if [ -z "$KEY_ENV" ] && [ -n "$PKEY_REL" ]; then
    # #2144 deploy lane: the key is a vault file in the fetch-vault checkout, never a CI secret
    KEY_FILE=""
    for c in "$VAULT_DIR/$PKEY_REL" "$VAULT_DIR/$SD/Providers/$PKEY_REL"; do
      [ -f "$c" ] && { KEY_FILE="$c"; break; }
    done
    [ -n "$KEY_FILE" ] || { echo "::error::[mesh-bridge] private key of profile '$PROFILE' (client $CLIENT) not in the vault checkout ($PKEY_REL). Run the fetch-vault action first; a lane never falls back to another identity."; exit 1; }
    PRIVATE_KEY=$(tr -d '[:space:]' < "$KEY_FILE")
    echo "[mesh-bridge] deploy lane profile $PROFILE: identity $CLIENT${TARGET_VM:+, target $TARGET_VM only}"
  else
    [ -n "$KEY_ENV" ] && [ -n "${!KEY_ENV:-}" ] \
      || { echo "::error::[mesh-bridge] profile '$PROFILE' (client $CLIENT) needs the CI secret in env var '${KEY_ENV:-<key_env undeclared>}' and it is empty. Mirror vault $SD/Providers/C_TOOLS-INFRA/c0-wireguard/$CLIENT-public/privatekey into that repo secret."; exit 1; }
    PRIVATE_KEY=$(printf '%s' "${!KEY_ENV}" | tr -d '[:space:]')
  fi
else
  CLIENT=$(jq -r '.native.ci_transport.client' "$CONFIG_JSON")
  KEY_REL=$(jq -r '.native.ci_transport.key' "$CONFIG_JSON")
  KEY_REL="${KEY_REL/#Shared\//$SD/}"
  KEY_FILE=""
  for c in "$VAULT_DIR/$KEY_REL" "$VAULT_DIR/$SD/Providers/$KEY_REL"; do
    [ -f "$c" ] && { KEY_FILE="$c"; break; }
  done
  [ -n "$KEY_FILE" ] || { echo "::error::[mesh-bridge] private key for wg-public client '$CLIENT' not in the vault checkout ($KEY_REL). Run the fetch-vault action first."; exit 1; }
  PRIVATE_KEY=$(tr -d '[:space:]' < "$KEY_FILE")
fi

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
ALLOWED="$WGP_SUBNET"
if [ -n "$TARGET_VM" ]; then
  # A lane reaches its target VM only: keep that VM's pair only (a hub target keeps every pair, the forward needs a spoke),
  # and narrow the client's AllowedIPs to the hub plus the target. The hub VM does not accept a client's own
  # connections, so a lane that targets the hub also lists the spokes it may forward through.
  TARGET_WGP=$(jq -r --arg n "$TARGET_VM" "$WGP.peers[] | select(.name==\$n) | .wg_ip // empty" "$CONS")
  [ -n "$TARGET_WGP" ] || { echo "::error::[mesh-bridge] target VM '$TARGET_VM' is not a wg-public peer in $CONS"; exit 1; }
  TARGET_ROLE=$(jq -r --arg n "$TARGET_VM" "$WGP.peers[] | select(.name==\$n) | .role // \"spoke\"" "$CONS")
  ALLOWED="$HUB_IP/32"
  if [ "$TARGET_WGP" != "$HUB_IP" ]; then
    PAIRS=$(printf '%s\n' "$PAIRS" | awk -v t="$TARGET_VM" '$1 == t')
    ALLOWED="$ALLOWED,$TARGET_WGP/32"
  else
    # hub target: the pairs stay (the ssh forward needs a spoke pair to jump through); only AllowedIPs bounds reach
    for sp in $(jq -r "$WGP.peers[] | select(.role!=\"hub\") | select((.role // \"spoke\") != \"standby\") | .wg_ip" "$CONS"); do
      ALLOWED="$ALLOWED,$sp/32"
    done
  fi
  [ -n "$PAIRS" ] || { echo "::error::[mesh-bridge] target VM '$TARGET_VM' has no wg0 address pair in $CONS"; exit 1; }
  echo "[mesh-bridge] lane AllowedIPs: $ALLOWED (target role: $TARGET_ROLE)"
fi
echo "[mesh-bridge] wg0 → wg-public pairs:"; echo "$PAIRS" | sed 's/^/  /'

SUDO=""; [ "$(id -u)" = 0 ] || SUDO=sudo
CONF_OUT=/tmp/mesh-bridge.conf
[ -z "${MESH_BRIDGE_RENDER_ONLY:-}" ] || CONF_OUT="$MESH_BRIDGE_RENDER_ONLY"
if [ -z "${MESH_BRIDGE_RENDER_ONLY:-}" ] && ! command -v wg-quick >/dev/null 2>&1 && command -v apt-get >/dev/null 2>&1; then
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
    printf 'PrivateKey = %s\n' "$PRIVATE_KEY"
    echo "Address = $CLIENT_IP/24"
    echo "MTU = 1380"
    echo "PostUp = $POSTUP"
    echo "PostDown = $POSTDOWN"
    echo
    echo "[Peer]"
    echo "PublicKey = $HUB_PUB"
    echo "Endpoint = $HUB_EP"
    echo "AllowedIPs = $ALLOWED"
    echo "PersistentKeepalive = 25"
  } > "$CONF_OUT" )
if [ -n "${MESH_BRIDGE_RENDER_ONLY:-}" ]; then echo "[mesh-bridge] rendered $CONF_OUT (render only)"; exit 0; fi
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
# Hub VM reachability (#2124, measured by the probe 49616708499): the wg-public hub forwards a client's traffic
# to every spoke but does not accept the client's own connections to the hub VM itself (all ports time out),
# while spoke VMs reach it. So when a mapped address does not answer :22, the runner holds an ssh local-forward
# through the first spoke that does: listener on this bridge's own address (<client ip>:422NN; the runner's own
# sshd already holds 0.0.0.0:22, run 49621339989) -> spoke -> <wg-public addr>:22, and DNATs <wg0 addr>:22 to
# that listener. The builder (host network) then reaches the hub VM at the same wg0 address it always used.
# Needs the fleet deploy key in TUNNEL_SSH_KEY (the OCI_SSH_KEY every deploy uses); users from build-gha.json.
GHA_JSON="${CLOUD_GHA_JSON:-$ROOT/1_cloud-configs/dist/build-gha.json}"
JUMP=""
while read -r name a b; do
  [ -n "$a" ] || continue
  if timeout 6 bash -c "exec 3<>/dev/tcp/$a/22" 2>/dev/null; then
    case "$name" in *-hub) ;; *) [ -z "$JUMP" ] && JUMP="$name $a" ;; esac
  fi
done <<< "$PAIRS"
fport=42200
while read -r name a b; do
  [ -n "$a" ] || continue
  timeout 6 bash -c "exec 3<>/dev/tcp/$a/22" 2>/dev/null && continue
  if [ -z "$JUMP" ] || [ -z "${TUNNEL_SSH_KEY:-}" ]; then
    echo "::warning::[mesh-bridge] $name $a :22 unreachable and no jump (spoke: ${JUMP:-none}, key: ${TUNNEL_SSH_KEY:+set}) — deploys to it will fail"
    continue
  fi
  fport=$((fport + 1))
  jn="${JUMP%% *}"; ja="${JUMP#* }"
  ju=$(jq -r --arg v "$jn" '.vms[$v].user // "ubuntu"' "$GHA_JSON" 2>/dev/null || echo ubuntu)
  ( umask 077; printf '%s\n' "$TUNNEL_SSH_KEY" > /tmp/mesh-bridge-jump.key )
  if ssh -f -N -o ExitOnForwardFailure=yes -o BatchMode=yes -o StrictHostKeyChecking=no -o ServerAliveInterval=15 \
       -i /tmp/mesh-bridge-jump.key -L "$CLIENT_IP:$fport:$b:22" "$ju@$ja" \
     && timeout 10 bash -c "exec 3<>/dev/tcp/$CLIENT_IP/$fport" 2>/dev/null; then
    $SUDO iptables -t nat -D OUTPUT -d "$a/32" -j DNAT --to-destination "$b" 2>/dev/null || true
    $SUDO iptables -t nat -I OUTPUT -d "$a/32" -p tcp --dport 22 -j DNAT --to-destination "$CLIENT_IP:$fport"
    $SUDO iptables -t nat -A OUTPUT -d "$a/32" -j DNAT --to-destination "$b"
    if timeout 10 bash -c "exec 3<>/dev/tcp/$a/22" 2>/dev/null; then
      echo "[mesh-bridge] $name $a :22 via ssh forward $CLIENT_IP:$fport through $jn ($ja) → $b:22"
    else
      echo "::warning::[mesh-bridge] $name $a :22 still unreachable after the forward — deploys to it will fail"
    fi
  else
    echo "::warning::[mesh-bridge] $name $a :22 forward through $jn failed — deploys to it will fail"
  fi
done <<< "$PAIRS"
out builder_wg=off
