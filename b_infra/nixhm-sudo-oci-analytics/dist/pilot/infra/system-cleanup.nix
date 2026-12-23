# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : cloudy-t-infra/b_infra/nixhm-sudo-oci-analytics/src/pilot/infra/system-cleanup.nix
# ║   Engine : 1_cicd/src/scripts/cloud-ship-nix-homemanager-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# Declarative system package cleanup
# Removes OS-level packages that conflict with nix-profile binaries.
# Runs on every home-manager activation to prevent drift.
#
# Why: Ubuntu/Fedora ship docker, containerd, runc, snapd etc. that
# shadow or conflict with nix-managed versions. This module ensures
# only nix binaries are used.
{ config, lib, pkgs, ... }:

let
  # Packages to remove — these conflict with nix-profile binaries
  # or are unnecessary on declaratively managed VMs
  debPackages = [
    "docker.io"
    "docker-ce"
    "docker-ce-cli"
    "docker-ce-rootless-extras"
    "docker-buildx-plugin"
    "docker-compose-plugin"
    "docker-model-plugin"
    "docker-compose"
    "containerd"
    "containerd.io"
    "runc"
    "snapd"
    "cloudflared"
    # #2112: the Oracle Cloud Agent's fluentd monitoring plugin. The agent itself is
    # removed below as bloatware, which orphaned this deb on oci-apps: its whole
    # /opt/unified-monitoring-agent tree is gone, the unit crash-looped with 203/EXEC
    # (51k restarts by 2026-12-14) and its /usr/lib units logged "marked executable"
    # on every daemon-reload. The fleet does not use OCI Monitoring/Logging: telemetry
    # is the fleet's own (log-shipper fluent-bit, health-agent, dagu health DAGs).
    # Plain remove (not purge): its postrm purge path rm's files without -f.
    "unified-monitoring-agent"
  ];

  rpmPackages = [
    "moby-engine"
    "moby-engine-nano"
    "moby-filesystem"
    "docker-cli"
    "docker-buildx"
    "containerd"
  ];

  debList = lib.concatStringsSep " " debPackages;
  rpmList = lib.concatStringsSep " " rpmPackages;

in {
  home.activation.systemCleanup = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    (
    trap 'echo "[system-cleanup] FAILED at line $LINENO (''${FUNCNAME[0]:-main}): $BASH_COMMAND" >&2' ERR
    CLEANUP_PREFIX="[system-cleanup]"
    # #2190 #2112 the activation runs with a nix PATH (busybox rm, no awk, no dpkg): `command -v dpkg` and `command -v rpm` both failed, so the package
    # block was SKIPPED SILENTLY on oci-apps (run 51118955768: no "removing conflicting system packages" and no "no conflicting" line) and the
    # unified-monitoring-agent deb stayed installed. The system tools are on the PATH for this block.
    PATH="$PATH:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"; export PATH
    SUDO=""
    for p in /usr/bin/sudo /run/wrappers/bin/sudo; do
      [ -x "$p" ] && SUDO="$p" && break
    done
    [ -z "$SUDO" ] && echo "$CLEANUP_PREFIX no sudo found, skipping" && exit 0

    # ── Kill bloatware services before package removal ──────────────
    # Oracle Cloud Agent: 3 Go processes eating ~20% CPU + 36MB on 1GB VMs
    # cloudflared: Cloudflare tunnel not needed (traffic via gcp-proxy Caddy)
    for svc in snap.oracle-cloud-agent.oracle-cloud-agent.service \
               snap.oracle-cloud-agent.oracle-cloud-agent-updater.service \
               cloudflared.service; do
      if $SUDO systemctl is-active "$svc" >/dev/null 2>&1; then
        $SUDO systemctl stop "$svc" 2>/dev/null || true
        $SUDO systemctl disable "$svc" 2>/dev/null || true
        $SUDO systemctl mask "$svc" 2>/dev/null || true
        echo "$CLEANUP_PREFIX stopped+masked $svc"
      fi
    done

    # Kill processes directly (catches non-systemd installs)
    for proc in cloudflared oracle-cloud-agent; do
      if $SUDO pkill -f "$proc" 2>/dev/null; then
        echo "$CLEANUP_PREFIX killed $proc processes"
      fi
    done

    # Remove Oracle Cloud Agent snap + snapd itself (frees ~80MB disk + RAM)
    if command -v snap >/dev/null 2>&1; then
      for s in oracle-cloud-agent core18; do
        if snap list "$s" >/dev/null 2>&1; then
          $SUDO snap stop "$s" 2>/dev/null || true
          $SUDO snap disable "$s" 2>/dev/null || true
          $SUDO snap remove "$s" 2>/dev/null || true
          echo "$CLEANUP_PREFIX removed snap: $s"
        fi
      done
      # Stop snapd itself — saves 5% CPU on E2 Micros
      $SUDO systemctl stop snapd snapd.socket snapd.seeded 2>/dev/null || true
      $SUDO systemctl disable snapd snapd.socket 2>/dev/null || true
      $SUDO systemctl mask snapd snapd.socket 2>/dev/null || true
      echo "$CLEANUP_PREFIX stopped+masked snapd"
    fi

    # snapd is gone but the login user's systemd manager still listens on its session-agent socket (unit file
    # removed), so every daemon-reload journals "snapd.session-agent.socket: Socket unit configuration has changed".
    # Stop only that orphan: a socket whose unit still exists is left alone.
    export XDG_RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
    orphan=snapd.session-agent.socket
    if [ "$(/usr/bin/systemctl --user show -p LoadState --value $orphan 2>/dev/null)" = not-found ] \
       && /usr/bin/systemctl --user is-active --quiet $orphan 2>/dev/null; then
      /usr/bin/systemctl --user stop $orphan && echo "$CLEANUP_PREFIX stopped the orphaned $orphan" || true
    fi

    if command -v dpkg >/dev/null 2>&1; then
      # Debian/Ubuntu
      TO_REMOVE=""
      for pkg in ${debList}; do
        if dpkg -l "$pkg" 2>/dev/null | grep -q '^ii'; then
          TO_REMOVE="$TO_REMOVE $pkg"
        fi
      done
      if [ -n "$TO_REMOVE" ]; then
        echo "$CLEANUP_PREFIX removing conflicting system packages:$TO_REMOVE"
        $SUDO apt-get remove -y $TO_REMOVE 2>&1 | tail -3
        $SUDO systemctl daemon-reload 2>/dev/null || true
      else
        echo "$CLEANUP_PREFIX no conflicting system packages found"
      fi

    elif command -v rpm >/dev/null 2>&1; then
      # Fedora/RHEL
      TO_REMOVE=""
      for pkg in ${rpmList}; do
        if rpm -q "$pkg" >/dev/null 2>&1; then
          TO_REMOVE="$TO_REMOVE $pkg"
        fi
      done
      if [ -n "$TO_REMOVE" ]; then
        echo "$CLEANUP_PREFIX removing conflicting system packages:$TO_REMOVE"
        $SUDO dnf remove -y $TO_REMOVE 2>&1 | tail -3
        $SUDO systemctl daemon-reload 2>/dev/null || true
      else
        echo "$CLEANUP_PREFIX no conflicting system packages found"
      fi
    fi

    # ── Orphaned standalone containerd store (#2113) ────────────────
    # The distro containerd removed above leaves its store behind. Docker here
    # runs its OWN managed containerd (root /var/lib/docker/containerd/daemon,
    # from /var/run/docker/containerd/containerd.toml), so /var/lib/containerd
    # is read by nothing: on oci-mail it held 11.4 GB last written 2026-03-08,
    # the single largest reclaimable item on a 45 GB disk at 87%. Purged only
    # when ALL hold: no distro containerd package installed, containerd.service
    # not active, docker's managed root is elsewhere, and the store has not
    # been written for 30 days. Anything else leaves it untouched and says why.
    ORPHAN=/var/lib/containerd
    if $SUDO test -d "$ORPHAN"; then
      _why=""
      if command -v dpkg >/dev/null 2>&1 && dpkg -l containerd containerd.io 2>/dev/null | grep -q '^ii'; then _why="a distro containerd package is installed"; fi
      if command -v rpm >/dev/null 2>&1 && rpm -q containerd >/dev/null 2>&1; then _why="a distro containerd package is installed"; fi
      $SUDO systemctl is-active --quiet containerd 2>/dev/null && _why="containerd.service is active"
      _root=$($SUDO sed -n 's/^root = "\(.*\)"/\1/p' /var/run/docker/containerd/containerd.toml 2>/dev/null | head -1)
      [ -n "$_root" ] || _why="docker's managed containerd root is unknown"
      [ "$_root" = "$ORPHAN" ] && _why="docker's managed containerd uses it"
      if [ -z "$_why" ] && $SUDO find "$ORPHAN" -maxdepth 2 -newermt "30 days ago" 2>/dev/null | grep -q .; then _why="written in the last 30 days"; fi
      if [ -z "$_why" ]; then
        _before=$(df -Pk / | awk 'NR==2{print $4}')
        $SUDO rm -rf --one-file-system "$ORPHAN"
        _after=$(df -Pk / | awk 'NR==2{print $4}')
        echo "$CLEANUP_PREFIX purged orphaned $ORPHAN (docker uses $_root): freed $(( (_after - _before) / 1024 )) MB"
      else
        echo "$CLEANUP_PREFIX kept $ORPHAN: $_why"
      fi
    fi
    ) || echo "[system-cleanup] FAILED — see errors above, activation continues"
  '';
}
