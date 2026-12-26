# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : b_infra/nixhm-sudo-oci-analytics/src/pilot/security/lynis.nix
# ║   Engine : 1_cicd/src/scripts/cloud-ship-nix-homemanager-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# security/lynis.nix — keep the distribution's daily lynis.service runnable (#2347).
#
# The unit and timer ship with the distro package; only a drop-in is declared:
# the stale PID file of an interrupted run is cleared before start, and a run
# that hangs is ended after one hour (it then fails the unit, an error).
#
# PATH (#2448): the system manager's PATH starts with the nix profile, and lynis
# takes the first hit on PATH for each tool. On oci-apps that gave it BusyBox
# stat, which has no --format: TIME-3185 got an empty value and the whole run
# exited 2. The host directories come first so lynis audits with the
# distribution's tools; the nix directories stay on PATH so nix-only binaries
# are still inventoried.
{ config, pkgs, lib, ... }:

{
  home.file = {
    ".local/share/c3-lynis/lynis-stale-pid.sh".source = ./lynis-stale-pid.sh;
    ".local/share/c3-lynis/10-c3.conf".text = ''
      [Service]
      Environment=PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${config.home.profileDirectory}/bin:/nix/var/nix/profiles/default/bin
      ExecStartPre=/opt/scripts/lynis-stale-pid.sh
      RuntimeMaxSec=1h
    '';
  };

  home.activation.installLynisDropin = lib.hm.dag.entryAfter ["linkGeneration"] ''
    (
    SUDO=""
    for p in /usr/bin/sudo /run/wrappers/bin/sudo /usr/local/bin/sudo; do
      [ -x "$p" ] && SUDO="$p" && break
    done
    [ -z "$SUDO" ] && echo "[lynis] no sudo — skipping" && exit 0
    timeout 10 $SUDO systemctl cat lynis.service >/dev/null 2>&1 || exit 0
    SRC="$HOME/.local/share/c3-lynis"
    $SUDO mkdir -p /opt/scripts /etc/systemd/system/lynis.service.d
    $SUDO cp -f "$SRC/lynis-stale-pid.sh" /opt/scripts/lynis-stale-pid.sh
    $SUDO chmod +x /opt/scripts/lynis-stale-pid.sh
    $SUDO cp -f "$SRC/10-c3.conf" /etc/systemd/system/lynis.service.d/10-c3.conf
    timeout 15 $SUDO systemctl daemon-reload || true
    ) || echo "[lynis] activation error (see above)"
  '';
}
