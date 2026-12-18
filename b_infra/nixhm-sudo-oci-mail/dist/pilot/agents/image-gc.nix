# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : src/modules/agents/image-gc.nix
# ║   Engine : b_infra/_shared/vm-pilot/build.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# image-gc (#2166, owner directive 2026-12-18): docker keeps no image history. Daily timer + the Ship deploy hook run
# scripts/image-gc.sh, which removes every image no running container uses (declared on-demand and job images kept, volumes never touched).
{ vmName }:

{ config, pkgs, lib, ... }:
{
  home.file.".local/share/vm-pilot/image-gc.sh" = {
    executable = true;
    source = ../scripts/image-gc.sh;
  };

  home.activation.installImageGc = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
    (
    SUDO=""
    for p in /usr/bin/sudo /run/wrappers/bin/sudo /usr/local/bin/sudo; do
      [ -x "$p" ] && SUDO="$p" && break
    done
    [ -z "$SUDO" ] && exit 0
    SRC="$HOME/.local/share/vm-pilot"
    $SUDO mkdir -p /opt/scripts /var/lib/image-gc
    $SUDO cp -f "$SRC/image-gc.sh" /opt/scripts/image-gc.sh
    $SUDO chmod +x /opt/scripts/image-gc.sh
    printf '%s\n' \
      "[Unit]" \
      "Description=Remove docker images no running container uses (declarative fleet: no image history)" \
      "After=docker.service" \
      "" \
      "[Service]" \
      "Type=oneshot" \
      "User=root" \
      "Environment=VM=${vmName}" \
      "Environment=PATH=$HOME/.nix-profile/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
      "ExecStart=/opt/scripts/image-gc.sh" \
      "TimeoutStartSec=30min" \
      "Nice=10" \
      | $SUDO tee /etc/systemd/system/image-gc.service > /dev/null
    printf '%s\n' \
      "[Unit]" \
      "Description=Docker image cleanup, daily 04:41 UTC" \
      "" \
      "[Timer]" \
      "OnCalendar=*-*-* 04:41:00" \
      "RandomizedDelaySec=300" \
      "Persistent=true" \
      "" \
      "[Install]" \
      "WantedBy=timers.target" \
      | $SUDO tee /etc/systemd/system/image-gc.timer > /dev/null
    $SUDO systemctl daemon-reload
    $SUDO systemctl enable image-gc.timer 2>/dev/null || true
    $SUDO systemctl restart image-gc.timer 2>/dev/null || true
    echo "[image-gc] timer deployed"
    ) || echo "[image-gc] FAILED - activation continues"
  '';
}
