# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : cloudy-t-infra/b_infra/nixhm-sudo-oci-analytics/src/pilot/agents/vault-backup.nix
# ║   Engine : 1_cicd/src/scripts/cloud-ship-nix-homemanager-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# vault-db-backup (#2166 step 5): systemd timer on the host that runs Vaultwarden (oci-apps). Replaces the CI workflow
# vault-db-backup.yml and the vault-backup WireGuard peer. See scripts/vault-db-backup.sh for what it does and why.
{ vmName }:

{ config, pkgs, lib, ... }:
{
  home.file.".local/share/vm-pilot/vault-db-backup.sh" = {
    executable = true;
    source = ../scripts/vault-db-backup.sh;
  };

  home.file.".local/share/vm-pilot/vault-db-verify.sh" = {
    executable = true;
    source = ../scripts/vault-db-verify.sh;
  };

  home.activation.installVaultDbBackup = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
    (
    SUDO=""
    for p in /usr/bin/sudo /run/wrappers/bin/sudo /usr/local/bin/sudo; do
      [ -x "$p" ] && SUDO="$p" && break
    done
    [ -z "$SUDO" ] && exit 0
    SRC="$HOME/.local/share/vm-pilot"
    $SUDO mkdir -p /opt/scripts /var/lib/vault-db-backup
    $SUDO cp -f "$SRC/vault-db-backup.sh" /opt/scripts/vault-db-backup.sh
    $SUDO chmod +x /opt/scripts/vault-db-backup.sh
    printf '%s\n' \
      "[Unit]" \
      "Description=Vaultwarden DB snapshot, age-encrypted, into the borg server" \
      "After=docker.service" \
      "" \
      "[Service]" \
      "Type=oneshot" \
      "User=root" \
      "Environment=VM=${vmName}" \
      "Environment=PATH=$HOME/.nix-profile/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
      "ExecStart=/opt/scripts/vault-db-backup.sh" \
      "TimeoutStartSec=15min" \
      "Nice=10" \
      | $SUDO tee /etc/systemd/system/vault-db-backup.service > /dev/null
    printf '%s\n' \
      "[Unit]" \
      "Description=Vaultwarden DB backup, nightly 03:17 UTC" \
      "" \
      "[Timer]" \
      "OnCalendar=*-*-* 03:17:00" \
      "RandomizedDelaySec=120" \
      "Persistent=true" \
      "" \
      "[Install]" \
      "WantedBy=timers.target" \
      | $SUDO tee /etc/systemd/system/vault-db-backup.timer > /dev/null
    $SUDO cp -f "$SRC/vault-db-verify.sh" /opt/scripts/vault-db-verify.sh
    $SUDO chmod +x /opt/scripts/vault-db-verify.sh
    printf '%s\n' \
      "[Unit]" \
      "Description=Vaultwarden DB backup re-verification (newest + one random older archive)" \
      "After=docker.service" \
      "" \
      "[Service]" \
      "Type=oneshot" \
      "User=root" \
      "Environment=VM=${vmName}" \
      "Environment=PATH=$HOME/.nix-profile/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
      "ExecStart=/opt/scripts/vault-db-verify.sh" \
      "TimeoutStartSec=15min" \
      "Nice=10" \
      | $SUDO tee /etc/systemd/system/vault-db-verify.service > /dev/null
    printf '%s\n' \
      "[Unit]" \
      "Description=Vaultwarden DB backup re-verification, weekly Sunday 05:41 UTC" \
      "" \
      "[Timer]" \
      "OnCalendar=Sun *-*-* 05:41:00" \
      "RandomizedDelaySec=300" \
      "Persistent=true" \
      "" \
      "[Install]" \
      "WantedBy=timers.target" \
      | $SUDO tee /etc/systemd/system/vault-db-verify.timer > /dev/null
    $SUDO systemctl daemon-reload
    $SUDO systemctl enable vault-db-backup.timer 2>/dev/null || true
    $SUDO systemctl restart vault-db-backup.timer 2>/dev/null || true
    $SUDO systemctl enable vault-db-verify.timer 2>/dev/null || true
    $SUDO systemctl restart vault-db-verify.timer 2>/dev/null || true
    echo "[vault-db-backup] timer deployed"
    ) || echo "[vault-db-backup] FAILED - activation continues"
  '';
}
