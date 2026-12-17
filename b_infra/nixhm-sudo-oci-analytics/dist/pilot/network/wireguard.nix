# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : cloudy-t-infra/b_infra/nixhm-sudo-oci-analytics/src/pilot/network/wireguard.nix
# ║   Engine : 1_cicd/src/scripts/cloud-ship-nix-homemanager-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# WireGuard mesh configuration module for Home Manager
# Private keys owned by vault, deployed via sops secrets pipeline
#
# Parameterized to support multiple meshes (wg0 + wg-public) per VM.
#
# Usage:
#   wg0       (default — backward compatible):
#     (import ./network/wireguard.nix { inherit vmName; })
#   wg-public:
#     (import ./network/wireguard.nix {
#       inherit vmName;
#       interfaceName = "wg-public";
#       meshKey       = "wireguard_public";
#       secretEnvName = "WG_PUBLIC_PRIVATE_KEY";
#     })
{
  vmName,
  interfaceName ? "wg0",
  meshKey       ? "wireguard",
  secretEnvName ? "WG_PRIVATE_KEY",
}:

{ config, lib, pkgs, ... }:

let
  # ── Mesh topology from _cloud-data-consolidated.json[.native.<meshKey>] ────
  # 2026-04-27 migrated: cloud-data-home-manager.json → _cloud-data-consolidated.json
  # 2026-05-09 parameterized: meshKey selects wg0 (.native.wireguard) or
  #            wg-public (.native.wireguard_public). Same hub-and-spoke logic.
  consolidated = builtins.fromJSON (builtins.readFile ../_cloud-data-consolidated.json);
  cloudData = {
    mesh = consolidated.native.${meshKey} or {};
  };

  # Endpoint in consolidated is "host:port" — split if public_ip/wg_port not present
  splitEndpoint = ep:
    let
      epStr = if ep == null then "" else ep;
      parts = lib.splitString ":" epStr;
    in {
      host = if (builtins.length parts) >= 1 then builtins.elemAt parts 0 else "";
      port = if (builtins.length parts) >= 2 then lib.toInt (builtins.elemAt parts 1) else (cloudData.mesh.port or 51820);
    };

  toTopoEntry = p:
    let ep = splitEndpoint (p.endpoint or null);
    in {
      address   = p.wg_ip;
      addressV6 = p.wg_ipv6 or null;
      endpoint  = p.public_ip or (if ep.host == "" then null else ep.host);
      port      = p.wg_port or ep.port;
      publicKey = p.wg_public_key;
      role      = p.role;
    };
  toClientEntry = name: c: {
    address   = c.wg_ip;
    addressV6 = c.wg_ipv6 or null;
    endpoint  = null;
    port      = null;
    publicKey = c.wg_public_key;
    role      = c.role;
    # Extra source addresses the hub accepts from this client (declared as
    # clients.<name>.extra_allowed_ips in the mesh owner's build.json).
    extraAllowedIps = c.extra_allowed_ips or [];
  };
  # Mesh ULA v6 subnet (null on IPv4-only meshes / wg-public until added)
  subnetV6 = cloudData.mesh.subnet_v6 or null;

  # Build topology from JSON peers (VMs) + clients (surface, termux)
  # Keep all peers (even with null keys) so every VM can find itself in the map.
  # Peers with null keys are excluded later when generating [Peer] blocks.
  allPeerEntries = builtins.listToAttrs (
    map (p: { name = p.name; value = toTopoEntry p; }) (cloudData.mesh.peers or [])
  );
  clientEntries = lib.mapAttrs toClientEntry (cloudData.mesh.clients or {});
  topologyRaw = allPeerEntries // clientEntries;

  # #2166 membership assertion. A key is rendered into a peer list ONLY if mesh.json declares the entry with class hub|vm|device
  # and status active|standby (consolidated.native.mesh_peers, generated from mesh.json). The hub used to take any keyed entry.
  # A retired or unknown entry, or a consolidated file without mesh_peers, fails the evaluation (the deploy), never a silent peer.
  meshPeersList = (consolidated.native.mesh_peers or {}).peers or null;
  meshByName =
    if meshPeersList == null then throw "wireguard.nix: consolidated native.mesh_peers is missing (regenerate dist from mesh.json); refusing to render peers without the declaration"
    else builtins.listToAttrs (map (p: { name = if (p.legacy_key or null) != null then p.legacy_key else p.id; value = p; }) meshPeersList);
  memberCheck = name:
    let p = meshByName.${name} or null; in
    if p == null then throw "wireguard.nix: '${name}' (mesh ${meshKey}) is not declared in mesh.json; an undeclared entry is never rendered as a peer"
    else if !(builtins.elem p.class [ "hub" "vm" "device" ]) then throw "wireguard.nix: '${name}' has class '${toString p.class}', only hub, vm or device may be peers"
    else if !(builtins.elem p.status [ "active" "standby" ]) then throw "wireguard.nix: '${name}' has status '${p.status}' in mesh.json, only active or standby entries may be peers"
    else true;
  topology = builtins.deepSeq (map memberCheck (builtins.attrNames topologyRaw)) topologyRaw;

  thisVm =
    if topology ? ${vmName} then topology.${vmName}
    else throw ''
      wireguard.nix: VM "${vmName}" not found in _cloud-data-consolidated.json native.${meshKey}.peers.
      Interface: ${interfaceName}
      Available peers: ${builtins.concatStringsSep ", " (builtins.attrNames topology)}
      Fix: ensure cloud-data submodule is up to date (git submodule update --remote)
    '';

  # ── Config generators ────────────────────────────────────────────────

  # #2124: extra hub addresses (native.<mesh>.hub_address / hub_address_v6). The hub role moved from
  # gcp-proxy to oci-analytics with the address peers and the mesh DNS know as "the hub" (10.0.0.1 /
  # fd0c:1d00::1); the hub keeps its own wg_ip as primary and carries these as /32 and /128 extras.
  # Spokes need nothing for them: their hub peer already routes the whole subnet. null = none.
  hubAddr   = cloudData.mesh.hub_address or null;
  hubAddrV6 = cloudData.mesh.hub_address_v6 or null;
  hubExtraAddrs = vm:
    lib.optionalString (hubAddr != null && hubAddr != vm.address) ", ${hubAddr}/32"
    + lib.optionalString (hubAddrV6 != null && hubAddrV6 != (vm.addressV6 or null)) ", ${hubAddrV6}/128";

  # Hub [Interface] with iptables forwarding + masquerade
  mkHubInterface = vm: ''
    [Interface]
    Address = ${vm.address}/24${lib.optionalString (vm.addressV6 or null != null) ", ${vm.addressV6}/64"}${hubExtraAddrs vm}
    ListenPort = ${toString vm.port}
    PrivateKey = __PRIVKEY__
    MTU = 1380
    PostUp = iptables -I FORWARD -i ${interfaceName} -j ACCEPT; iptables -I FORWARD -o ${interfaceName} -j ACCEPT; iptables -t nat -A POSTROUTING -s ${cloudData.mesh.subnet} -o ${interfaceName} -j MASQUERADE${lib.optionalString (subnetV6 != null) "; ip6tables -t nat -A POSTROUTING -s ${subnetV6} -o ${interfaceName} -j MASQUERADE || true"}
    PostDown = iptables -D FORWARD -i ${interfaceName} -j ACCEPT; iptables -D FORWARD -o ${interfaceName} -j ACCEPT; iptables -t nat -D POSTROUTING -s ${cloudData.mesh.subnet} -o ${interfaceName} -j MASQUERADE${lib.optionalString (subnetV6 != null) "; ip6tables -t nat -D POSTROUTING -s ${subnetV6} -o ${interfaceName} -j MASQUERADE || true"}
  '';

  # Spoke [Interface] — allow WireGuard traffic to reach Docker port mappings
  mkSpokeInterface = vm: ''
    [Interface]
    Address = ${vm.address}/24${lib.optionalString (vm.addressV6 or null != null) ", ${vm.addressV6}/64"}
    ListenPort = ${toString vm.port}
    PrivateKey = __PRIVKEY__
    MTU = 1380
    PostUp = iptables -I FORWARD -i ${interfaceName} -j ACCEPT; iptables -I FORWARD -o ${interfaceName} -j ACCEPT
    PostDown = iptables -D FORWARD -i ${interfaceName} -j ACCEPT; iptables -D FORWARD -o ${interfaceName} -j ACCEPT
  '';

  # [Peer] block for a given peer VM
  mkPeer = name: peer: ''

    [Peer]
    # ${name}
    PublicKey = ${peer.publicKey}
  '' + (if peer.endpoint != null then
    "Endpoint = ${peer.endpoint}:${toString peer.port}\n"
  else "") +
  (if peer.role == "client" then
    "AllowedIPs = ${peer.address}/32${lib.optionalString (peer.addressV6 or null != null) ", ${peer.addressV6}/128"}${lib.concatMapStrings (ip: ", ${ip}") (peer.extraAllowedIps or [])}\n"
  else if peer.role == "hub" then
    "AllowedIPs = ${cloudData.mesh.subnet}${lib.optionalString (subnetV6 != null) ", ${subnetV6}"}\n"
  else
    "AllowedIPs = ${peer.address}/32${lib.optionalString (peer.addressV6 or null != null) ", ${peer.addressV6}/128"}\n"
  ) + (if peer.endpoint != null
       then "PersistentKeepalive = 25\n"
       else "");
  # ^^ Emit PersistentKeepalive ONLY when an Endpoint is also set.
  # WireGuard's keepalive timer requires an endpoint to send to; setting
  # the keepalive without an endpoint puts the peer into a permanent
  # `(einval)` retry loop (every 5s the kernel tries to send and fails),
  # which silently blocks inbound handshakes from that peer's pubkey
  # from being credited. Symptom: phone WG client tx>0 / rx=0,
  # `wg show <iface> latest-handshakes` stays at 0, and dyndbg shows
  # "Sending handshake initiation to peer N ((einval))" looping
  # without any "Receiving handshake initiation from peer N".
  # Roaming clients (termux, surface) have no endpoint in the SoT —
  # the hub must NOT push keepalives at them; they push at the hub.

  # Derive hub name from topology (the peer with role == "hub")
  hubName = (lib.findFirst (p: p.role == "hub") { name = "gcp-proxy"; } (cloudData.mesh.peers or [])).name;

  # Hub config: interface + ALL other peers (skip peers with null publicKey and standby VMs).
  # #2124: role "standby" = a VM declared out of path (gcp-proxy after its GCP project was suspended);
  # it is never a peer of anyone, so a stale copy of it coming back cannot claim an address in the mesh.
  mkHubConfig =
    let
      hub = topology.${hubName};
      peers = lib.filterAttrs (n: v: n != hubName && v.publicKey != null && (v.role or null) != "standby") topology;
    in mkHubInterface hub
       + lib.concatStrings (lib.mapAttrsToList mkPeer peers);

  # Direct spoke-to-spoke peers (#1989). On wg0 every VM spoke also peers directly with every OTHER VM
  # spoke that is reachable (role == "spoke", an endpoint and a key declared in mesh.peers), so VM-to-VM
  # traffic (caddy-public on oci-analytics -> Stalwart JMAP on oci-mail, oci-analytics -> oci-apps, ...)
  # no longer hairpins through the hub. Each direct peer is a /32 (mkPeer, role spoke); the hub peer keeps
  # the whole subnet, and WireGuard cryptokey routing picks the longest prefix, so a direct /32 wins and the
  # hub still carries the rest of the subnet (clients, the hub itself, a spoke whose key is unknown).
  # Clients (phones, termux, surface, runners) have role "client" and stay hub-only: they are never spokes
  # here. The set is derived from mesh.peers, never hand-listed: a new spoke appears on every other spoke
  # with no edit here. wg-public keeps hub-and-spoke (declared peers only, mesh.json): the rule is wg0-only.
  #
  # SWITCH, default OFF: mesh.direct_spoke_peers (declared in config.json native.wireguard.direct_spoke_peers,
  # carried by the consolidated artifact). false or absent = hub-and-spoke exactly as before #1989: a spoke
  # config is the hub peer and nothing else. Rollout precondition before declaring it true: a direct pair works
  # only when BOTH ends carry the peer AND UDP 51820 is allowed between the two spokes' public addresses (OCI
  # security lists and the host firewall). Enabling it one VM at a time blackholes the pair in BOTH directions:
  # the side that has the /32 sends to it instead of the hub, and drops the other side's packets arriving
  # through the hub. So it must be activated on all spokes in one watched window (oci-mail is an opt-in
  # home-manager VM and does not ship with the others), or be made safe first. Incident 2026-12-01: only
  # oci-apps received the peers and lost oci-mail and oci-analytics over the mesh for about 22 hours.
  directSpokePeersEnabled = (cloudData.mesh.direct_spoke_peers or false) == true;

  directSpokePeers = name:
    lib.optionalAttrs (meshKey == "wireguard" && directSpokePeersEnabled)
      (lib.filterAttrs
        (n: v: n != name && n != hubName
               && (v.role or null) == "spoke"
               && v.publicKey != null
               && v.endpoint != null)
        allPeerEntries);

  # Spoke config: interface + hub peer + direct spoke peers (wg0, only when the switch above is on)
  mkSpokeConfig = name:
    let
      spoke = topology.${name};
      hub = topology.${hubName};
    in mkSpokeInterface spoke
       + mkPeer hubName hub
       + lib.concatStrings (lib.mapAttrsToList mkPeer (directSpokePeers name));

  # A standby VM (#2124) gets no interface config at all from this module.
  isStandby = (thisVm.role or null) == "standby";

  # Select the right config for this VM
  # Assert this VM's own public key is present (null means stale cloud-data)
  wgTemplate =
    if thisVm.publicKey == null then
      throw ''
        wireguard.nix: VM "${vmName}" has null wg_public_key in _cloud-data-consolidated.json (mesh ${meshKey}).
        Interface: ${interfaceName}
        This usually means the cloud-data submodule is stale. Fix:
          1. Regenerate cloud-data (push to cloud-data repo, or run derive-cloud-data)
          2. Update submodule: git submodule update --remote
      ''
    else if thisVm.role == "hub" then mkHubConfig
    else mkSpokeConfig vmName;

  # Activation slot uses the interface name so wg0 + wg-public coexist as
  # distinct activation entries (home.activation attrs must be unique).
  activationSlot = "wireguard_" + lib.replaceStrings ["-"] ["_"] interfaceName;

in {
  # Only the wg0 invocation publishes WIREGUARD_IP into the shell env (avoid
  # clobbering — wg0 is the canonical "the WG IP" for tooling).
  home.sessionVariables = lib.optionalAttrs (interfaceName == "wg0" && thisVm.address != null) {
    WIREGUARD_IP = thisVm.address;
  };

  programs.bash.bashrcExtra = lib.optionalString (interfaceName == "wg0" && thisVm.address != null) ''
    # WireGuard mesh IP (also in home.sessionVariables for login shells)
    export WIREGUARD_IP="${thisVm.address}"
  '';

  home.activation.${activationSlot} = if isStandby then lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    echo "[wireguard:${interfaceName}] ${vmName} is declared standby (#2124) - no ${interfaceName} config managed"
  '' else lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    _wg_rc=0
    (
    trap 'echo "[wireguard:${interfaceName}] FAILED at line $LINENO (''${FUNCNAME[0]:-main}): $BASH_COMMAND" >&2' ERR
    WG_CONF="/etc/wireguard/${interfaceName}.conf"
    WG_LOG_PREFIX="[wireguard:${interfaceName}]"

    # Find sudo (not in PATH during home-manager activation)
    SUDO=""
    for p in /usr/bin/sudo /run/wrappers/bin/sudo /usr/local/bin/sudo; do
      [ -x "$p" ] && SUDO="$p" && break
    done
    if [ -z "$SUDO" ]; then
      echo "$WG_LOG_PREFIX ERROR: sudo not found — cannot manage WireGuard"
      exit 1
    fi

    # 1. Read private key from sops secrets (deployed by build.sh secrets)
    VM_NAME_UPPER=$(echo "${vmName}" | tr '[:lower:]-' '[:upper:]_')
    SECRETS_DIR="$HOME/.config/home-manager/.secrets.d"
    SECRET_FILE="$SECRETS_DIR/${secretEnvName}_$VM_NAME_UPPER"

    # STRICT: key MUST come from sops secrets. No fallback, no generation, no reading existing config.
    if [ ! -f "$SECRET_FILE" ]; then
      echo "$WG_LOG_PREFIX FATAL: WG private key not found at $SECRET_FILE"
      echo "$WG_LOG_PREFIX Fix: ensure sops secrets.yaml has ${secretEnvName}_$VM_NAME_UPPER and redeploy"
      exit 1
    fi
    PRIVKEY=$(cat "$SECRET_FILE" | tr -d '[:space:]')
    echo "$WG_LOG_PREFIX Read private key from secrets ($SECRET_FILE)"

    $SUDO mkdir -p /etc/wireguard

    # 2. Generate new config from template with injected key
    # NOTE: heredoc closer MUST be at column 0 (bash quirk). Use printf via
    # a nix variable so we never depend on heredoc indentation behavior.
    TEMPLATE=${lib.escapeShellArg wgTemplate}
    NEW_CONF=$(echo "$TEMPLATE" | sed "s|__PRIVKEY__|$PRIVKEY|")

    # 2b. #2166 the DECLARED peer list for the reconciler, taken from the very text that becomes ${interfaceName}.conf:
    #     one "<public key> <AllowedIPs>" line per [Peer], sorted, never a private key. The meta file carries its
    #     sha256 and line count, so the reconciler can tell a tampered or truncated list from a real one
    #     (an integrity check, not a removal cap). Written on every activation, changed config or not.
    # No awk here: the home-manager activation PATH carries coreutils only (a first version with awk wrote an EMPTY list).
    DECL_TXT=$(printf '%s\n' "$NEW_CONF" | {
      _k=""; _a=""
      while IFS= read -r _l; do
        case "$_l" in
          "[Peer]") [ -n "$_k" ] && printf '%s %s\n' "$_k" "$_a"; _k=""; _a="" ;;
          PublicKey*) _k=$(printf '%s' "''${_l#*=}" | tr -d ' \t') ;;
          AllowedIPs*) _a=$(printf '%s' "''${_l#*=}" | tr -d ' \t') ;;
        esac
      done
      [ -n "$_k" ] && printf '%s %s\n' "$_k" "$_a"
      true
    } | sort)
    printf '%s\n' "$DECL_TXT" | $SUDO tee "/etc/wireguard/${interfaceName}.declared" > /dev/null
    # conf_sha256: sha256 of the interface config exactly as this activation writes it. The reconciler compares it with the
    # file on disk, so a hand edit of /etc/wireguard/${interfaceName}.conf is reported until the next deploy rewrites it.
    printf 'sha256=%s\ncount=%s\nconf_sha256=%s\n' "$(printf '%s\n' "$DECL_TXT" | sha256sum | cut -d' ' -f1)" "$(printf '%s\n' "$DECL_TXT" | grep -c .)" "$(printf '%s\n' "$NEW_CONF" | sha256sum | cut -d' ' -f1)" \
      | $SUDO tee "/etc/wireguard/${interfaceName}.declared.meta" > /dev/null
    $SUDO chmod 600 "/etc/wireguard/${interfaceName}.declared" "/etc/wireguard/${interfaceName}.declared.meta"

    # 3. Compare with current live config (use sudo — /etc/wireguard is 700 root:root)
    CURRENT=""
    if $SUDO test -f "$WG_CONF"; then
      CURRENT=$($SUDO cat "$WG_CONF" 2>/dev/null || true)
    fi

    if [ "$NEW_CONF" = "$CURRENT" ]; then
      echo "$WG_LOG_PREFIX ${interfaceName}.conf unchanged"
    else
      echo "$WG_LOG_PREFIX ${interfaceName}.conf changed - deploying"
      echo "$NEW_CONF" | $SUDO tee "$WG_CONF" > /dev/null
      $SUDO chmod 600 "$WG_CONF"
      $SUDO chown root:root "$WG_CONF"
    fi
    if $SUDO systemctl is-active wg-quick@${interfaceName} >/dev/null 2>&1; then
      # Live-apply WITHOUT downing the interface: a full restart drops every mesh connection, including the deploy's own SSH.
      WG_CMD="$HOME/.nix-profile/bin/wg"
      WG_QUICK_BIN="$HOME/.nix-profile/bin/wg-quick"
      # #2166 syncconf runs on EVERY activation (not only when the config text changed), so a peer added at runtime with
      # `wg set` cannot survive a deploy, and a failed sync fails the activation (exit 77, handled after the subshell) and alerts.
      _sync_fail() {
        echo "$WG_LOG_PREFIX ERROR: $1" >&2
        for _b in "http://10.0.0.6:8090" "https://rss.diegonmarcos.com"; do
          for _c in curl /usr/bin/curl; do
            $_c -sf --max-time 5 -X POST "$_b/health_mesh" -H "Title: [${vmName}] wg syncconf failed (${interfaceName})" -H "Priority: 5" -H "Tags: wireguard,deploy" -d "$1; the deploy fails" >/dev/null 2>&1 && break 2
          done
        done
        exit 77
      }
      STRIPPED=$($SUDO "$WG_QUICK_BIN" strip ${interfaceName} 2>/dev/null) && [ -n "$STRIPPED" ] || _sync_fail "wg-quick strip ${interfaceName} gave no config"
      echo "$STRIPPED" | $SUDO "$WG_CMD" syncconf ${interfaceName} /dev/stdin || _sync_fail "wg syncconf ${interfaceName} failed"
      echo "$WG_LOG_PREFIX ${interfaceName} peers synced live (no restart)"
      # Apply [Interface] Address entries live (add-only; present → ignored).
      echo "$NEW_CONF" | sed -n 's/^Address[[:space:]]*=[[:space:]]*//p' | tr ',' '\n' | while read -r _a; do
        _a=$(echo "$_a" | tr -d '[:space:]'); [ -n "$_a" ] && { $SUDO ip address add "$_a" dev ${interfaceName} 2>/dev/null || true; }
      done
      # Routes for peers' AllowedIPs (#2124). `wg syncconf` adds peers but never their routes (wg-quick
      # only adds them at `up`), so an AllowedIP that arrives on a live interface (a new client, a new
      # extra_allowed_ips row, the hub role moving here) had no route until the next reboot. Same rule as
      # wg-quick's add_route: add `<prefix> dev ${interfaceName}` only when no route on this interface
      # already covers it; /0 (default routes) are never touched here.
      $SUDO "$WG_CMD" show ${interfaceName} allowed-ips 2>/dev/null | cut -f2- | tr ' ' '\n' | grep '/' | sort -u | while read -r _p; do
        case "$_p" in */0) continue ;; esac
        _fam=-4; case "$_p" in *:*) _fam=-6 ;; esac
        if [ -z "$($SUDO ip $_fam route show dev ${interfaceName} match "$_p" 2>/dev/null)" ]; then
          $SUDO ip $_fam route add "$_p" dev ${interfaceName} 2>/dev/null && echo "$WG_LOG_PREFIX route $_p dev ${interfaceName} added" || true
        fi
      done
      echo "$WG_LOG_PREFIX ${interfaceName} live-synced (peers + addresses + routes, no SSH-dropping restart)"
    fi

    # 4. Ensure systemd unit + start wg-quick@${interfaceName} (Fedora/Debian don't ship
    #    wg-quick@.service — install one pointing at HM's nix-profile binary).
    WG_UNIT="/etc/systemd/system/wg-quick@.service"
    WG_BIN="$HOME/.nix-profile/bin/wg-quick"
    WG_BIN_DIR="$HOME/.nix-profile/bin"
    if [ -x "$WG_BIN" ] && ! $SUDO test -f "$WG_UNIT"; then
      echo "$WG_LOG_PREFIX installing $WG_UNIT"
      printf '%s\n' \
        "[Unit]" \
        "Description=WireGuard via wg-quick(8) for %I" \
        "After=network-online.target nss-lookup.target" \
        "Wants=network-online.target nss-lookup.target" \
        "PartOf=wg-quick.target" \
        "Documentation=man:wg-quick(8)" \
        "" \
        "[Service]" \
        "Type=oneshot" \
        "RemainAfterExit=yes" \
        "ExecStart=$WG_BIN up %i" \
        "ExecStop=$WG_BIN down %i" \
        "Environment=WG_ENDPOINT_RESOLUTION_RETRIES=infinity" \
        "Environment=PATH=$WG_BIN_DIR:/usr/sbin:/usr/bin:/sbin:/bin" \
        "" \
        "[Install]" \
        "WantedBy=multi-user.target" \
        | $SUDO tee "$WG_UNIT" > /dev/null
      $SUDO systemctl daemon-reload
    fi

    # 5. Enable + start wg-quick@${interfaceName} if not already running
    if ! $SUDO systemctl is-enabled wg-quick@${interfaceName} >/dev/null 2>&1; then
      $SUDO systemctl enable wg-quick@${interfaceName} >/dev/null 2>&1 || true
    fi
    if ! $SUDO systemctl is-active wg-quick@${interfaceName} >/dev/null 2>&1; then
      echo "$WG_LOG_PREFIX starting wg-quick@${interfaceName}"
      $SUDO systemctl start wg-quick@${interfaceName} 2>&1 \
        || $SUDO "$WG_BIN" up ${interfaceName} 2>&1 | sed "s/^/$WG_LOG_PREFIX wg-quick: /"
    fi
    ) || _wg_rc=$?
    if [ "''${_wg_rc:-0}" -eq 77 ]; then
      echo "[wireguard:${interfaceName}] syncconf FAILED (#2166): failing the activation" >&2
      exit 1
    elif [ "''${_wg_rc:-0}" -ne 0 ]; then
      echo "[wireguard:${interfaceName}] FAILED — see errors above, activation continues"
    fi
  '';
}
