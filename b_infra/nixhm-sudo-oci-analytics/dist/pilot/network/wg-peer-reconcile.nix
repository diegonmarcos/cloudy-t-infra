# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : cloudy-t-infra/b_infra/nixhm-sudo-oci-analytics/src/pilot/network/wg-peer-reconcile.nix
# ║   Engine : 1_cicd/src/scripts/cloud-ship-nix-homemanager-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# wg-peer-reconcile (#2166): systemd timer, every 5 minutes, on every VM that runs WireGuard.
# Only peers declared in mesh.json can be peers: the reconciler compares the live peers and their AllowedIPs with the
# declared list wireguard.nix renders (<if>.declared + .declared.meta), writes /var/lib/wg-peer-reconcile/report.json
# (read by the c3 API) and alerts at ntfy priority 5 on every run that has a finding.
# Mode comes from the generated consolidated data (mesh.json meshes.wg0.peer_reconcile_vms for this VM, else meshes.wg0.peer_reconcile): only the literal "enforce"
# removes undeclared peers; anything else is report-only. Report is the shipped default.
{ vmName }:

{ config, pkgs, lib, ... }:
let
  consolidated = builtins.fromJSON (builtins.readFile ../_cloud-data-consolidated.json);
  wgDecl = consolidated.native.wireguard;
  # per-VM override first (mesh.json meshes.wg0.peer_reconcile_vms), then the mesh-wide default
  vmMode = (wgDecl.peer_reconcile_vms or {}).${vmName} or (wgDecl.peer_reconcile or "report");
  mode = if vmMode == "enforce" then "enforce" else "report";
in {
  home.file.".local/share/vm-pilot/wg-peer-reconcile.sh" = {
    executable = true;
    source = ../scripts/wg-peer-reconcile.sh;
  };

  home.file.".local/share/vm-pilot/wg-peer-reconcile.mode".text = mode + "\n";

  home.activation.installWgPeerReconcile = lib.hm.dag.entryAfter [ "linkGeneration" "wireguard_wg0" ] ''
    (
    SUDO=""
    for p in /usr/bin/sudo /run/wrappers/bin/sudo /usr/local/bin/sudo; do
      [ -x "$p" ] && SUDO="$p" && break
    done
    [ -z "$SUDO" ] && exit 0

    SRC="$HOME/.local/share/vm-pilot"
    $SUDO mkdir -p /opt/scripts /var/lib/wg-peer-reconcile /etc/wireguard
    $SUDO cp -f "$SRC/wg-peer-reconcile.sh" /opt/scripts/wg-peer-reconcile.sh
    $SUDO chmod +x /opt/scripts/wg-peer-reconcile.sh
    $SUDO cp -f "$SRC/wg-peer-reconcile.mode" /etc/wireguard/peer-reconcile.mode
    $SUDO chmod 600 /etc/wireguard/peer-reconcile.mode
    printf '%s\n' \
      "[Unit]" \
      "Description=WireGuard peer reconciler (only declared peers may be peers)" \
      "After=wg-quick@wg0.service" \
      "" \
      "[Service]" \
      "Type=oneshot" \
      "User=root" \
      "Environment=VM=${vmName}" \
      "Environment=WG=$HOME/.nix-profile/bin/wg" \
      "Environment=PATH=$HOME/.nix-profile/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
      "ExecStart=/opt/scripts/wg-peer-reconcile.sh" \
      "SuccessExitStatus=0 1 2" \
      "MemoryMax=32M" \
      "CPUQuota=10%" \
      | $SUDO tee /etc/systemd/system/wg-peer-reconcile.service > /dev/null
    printf '%s\n' \
      "[Unit]" \
      "Description=WireGuard peer reconciler, every 5 minutes" \
      "" \
      "[Timer]" \
      "OnBootSec=2min" \
      "OnUnitActiveSec=5min" \
      "AccuracySec=15s" \
      "Persistent=true" \
      "" \
      "[Install]" \
      "WantedBy=timers.target" \
      | $SUDO tee /etc/systemd/system/wg-peer-reconcile.timer > /dev/null
    $SUDO systemctl daemon-reload
    $SUDO systemctl enable wg-peer-reconcile.timer 2>/dev/null || true
    $SUDO systemctl restart wg-peer-reconcile.timer 2>/dev/null || true
    echo "[wg-peer-reconcile] timer deployed (mode=${mode})"
    ) || echo "[wg-peer-reconcile] FAILED - activation continues"
  '';
}
