# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : an1-cloudy-t-infra/b_infra/nixhm-sudo-oci-analytics/src/pilot/agents/c3-store.nix
# ║   Engine : 1_cicd/src/scripts/cloud-ship-nix-homemanager-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# agents/c3-store.nix — c3-stored, the per-host pull agent of the fleet factory (ticket #2150).
#
# FETCH (registry digests, GitHub Releases, the home-manager generation CI built), optional DOWNLOAD (gated
# pre-pull by digest) and REPORT per item to the c3 API over the mesh. INSTALL is never done here: it stays on
# the CI-gated deploy path (disk headroom, consent, provenance, newest-wins lanes).
#
# Declared once, every VM gets it. The catalog is rendered from the same consolidated data the rest of the
# module reads (_home_manager.vms.<vm>.containers -> services.<name>.containers.*.image). Per-VM overrides live
# in the VM's build.json "protection" block, like vm_pilotd_shadow:
#   c3_store_enabled (bool, default true), c3_store_poll_interval_s (default 600), c3_store_command_poll_s (default 15), c3_store_predownload (default false),
#   c3_store_install_policy (manual | auto-when-gates-pass, default manual), c3_store_max_download_mb (default 300), c3_store_min_free_gb (default: the VM's gha.min_free_gb, else 5).
#
# Resource budget (oci-mail/oci-analytics are 1 GB): user systemd unit with MemoryMax 24M, CPUQuota 10%, Nice 15,
# OOMScoreAdjust 900 (first to be killed); the binary is a static musl build, about 3 MB resident.
#
# Binary delivery (same pattern as vm-pilotd): a pinned GitHub release asset built by CI (cloudy-u-desktop
# c3-store.yml), fetched at activation with a sha256 check, installed atomically into ~/.local/bin; any failure
# leaves the VM exactly as it was. Docker access: the VM user's own docker group membership.
{ vmName }:
{ config, pkgs, lib, ... }:
let
  consolidated = builtins.fromJSON (builtins.readFile ../_cloud-data-consolidated.json);
  defaults     = consolidated.native.protection or {};
  vm           = consolidated._home_manager.vms.${vmName};
  prot         = vm.protection or {};
  cfg          = key: fallback: prot.${key} or (defaults.${key} or fallback);

  releaseTag   = "c3-stored-89d604670f75";

  enabled      = cfg "c3_store_enabled" true;
  home         = vm.home;
  arch         = vm.specs.arch;
  services     = consolidated.services;

  # catalog: every declared container of this VM that names an image
  containerItems = lib.concatMap (svcName:
    let s = services.${svcName} or null; in
    if s == null then [] else
    lib.concatMap (key:
      let c = s.containers.${key}; in
      if (c ? image) && c.image != null && c.image != "" then [{
        id = c.container_name or key;
        name = c.container_name or key;
        image = c.image;
        container = c.container_name or key;
        service = s.folder or null;
      }] else []
    ) (builtins.attrNames (s.containers or {}))
  ) vm.containers;

  apiUpstream = (services."cloudy-c3-api".upstream or "10.0.0.6:8081");

  conf = {
    schema = 1;
    host = vmName;
    inherit arch;
    poll_interval_s = cfg "c3_store_poll_interval_s" 600;
    # #2486 each command poll is a new curl process: a micro host polls less often (build.json protection.c3_store_command_poll_s).
    command_poll_s = cfg "c3_store_command_poll_s" 15;
    api_bases = [ "http://${apiUpstream}" "http://10.1.0.4:8081" ];
    docker_socket = "/var/run/docker.sock";
    docker_config = "${home}/.docker/config.json";
    state_dir = "${home}/.local/state/c3-store";
    predownload = cfg "c3_store_predownload" false;
    # manual (default) | auto-when-gates-pass: phase 1 only reports it; the daemon never installs (CI-gated deploy path owns INSTALL)
    install_policy = cfg "c3_store_install_policy" "manual";
    max_download_mb = cfg "c3_store_max_download_mb" 300;
    min_free_gb = cfg "c3_store_min_free_gb" ((vm.gha or {}).min_free_gb or 5);
    disk_path = "/";
    items = containerItems;
    hm = {
      image = "ghcr.io/diegonmarcos/nixhm-sudo-${vmName}:latest";
      profile_link = "${home}/.local/state/nix/profiles/home-manager";
    };
    releases = [
      { id = "c3-stored"; name = "c3-stored (this agent)"; repo = "diegonmarcos/cloudy-u-desktop"; tag_prefix = "c3-stored-"; running_file = "${home}/.local/share/c3-store/tag"; }
      { id = "vm-pilotd"; name = "vm-pilotd (host daemon)"; repo = "diegonmarcos/cloudy-t-infra"; tag_prefix = "vm-pilotd-"; running_file = "/opt/scripts/vm-pilotd.tag"; }
    ];
  };

  fetchScript = ''
    #!/bin/sh
    # Fetch the pinned c3-stored release asset for this architecture and install it atomically (user level, no sudo).
    # Exit 0 = binary in place (new or already current); exit 1 = nothing changed.
    # home-manager activation runs with a minimal PATH: take curl and coreutils from the closure
    export PATH="${lib.makeBinPath [ pkgs.curl pkgs.coreutils ]}:$PATH"
    export SSL_CERT_FILE="${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"
    TAG="$1"
    DEST="$HOME/.local/bin/c3-stored"
    TAGFILE="$HOME/.local/share/c3-store/tag"
    case "$(uname -m)" in
      x86_64)  A=amd64 ;;
      aarch64) A=arm64 ;;
      *) echo "[c3-store] unsupported arch $(uname -m)"; exit 1 ;;
    esac
    if [ -x "$DEST" ] && [ "$(cat "$TAGFILE" 2>/dev/null)" = "$TAG" ]; then
      echo "[c3-store] binary already at $TAG"; exit 0
    fi
    BASE="https://github.com/diegonmarcos/cloudy-u-desktop/releases/download/$TAG"
    T=$(mktemp -d) || exit 1
    trap 'rm -rf "$T"' EXIT
    curl -fsSL --max-time 90 -o "$T/bin" "$BASE/c3-stored-linux-$A" || { echo "[c3-store] download failed"; exit 1; }
    curl -fsSL --max-time 30 -o "$T/sum" "$BASE/c3-stored-linux-$A.sha256" || { echo "[c3-store] checksum download failed"; exit 1; }
    WANT=$(cut -d' ' -f1 "$T/sum")
    GOT=$(sha256sum "$T/bin" | cut -d' ' -f1)
    [ -n "$WANT" ] && [ "$WANT" = "$GOT" ] || { echo "[c3-store] checksum mismatch"; exit 1; }
    chmod 755 "$T/bin"
    mkdir -p "$HOME/.local/bin" "$HOME/.local/share/c3-store"
    mv -f "$T/bin" "$DEST.new" && mv -f "$DEST.new" "$DEST" && echo "$TAG" > "$TAGFILE"
    echo "[c3-store] installed $TAG ($A)"
  '';
in
lib.mkIf enabled {
  home.file.".config/c3-store/config.json".text = builtins.toJSON conf;

  home.file.".local/share/c3-store/fetch-c3-stored.sh" = {
    executable = true;
    text = fetchScript;
  };

  systemd.user.services.c3-store = {
    Unit = {
      Description = "c3-stored: fleet pull agent (Fetch, Download, Report; never installs)";
      After = [ "network-online.target" ];
    };
    Service = {
      ExecStart = "%h/.local/bin/c3-stored run --config %h/.config/c3-store/config.json";
      Restart = "always";
      RestartSec = "30";
      MemoryHigh = "20M";
      MemoryMax = "24M";
      CPUQuota = "10%";
      TasksMax = "64";
      Nice = "15";
      OOMScoreAdjust = "900";
    };
    Install.WantedBy = [ "default.target" ];
  };

  home.activation.installC3Store = lib.hm.dag.entryAfter ["linkGeneration"] ''
    (
    case "${releaseTag}" in *PENDING*) echo "[c3-store] release tag not pinned yet - skipped"; exit 0 ;; esac
    if ! timeout 150 sh "$HOME/.local/share/c3-store/fetch-c3-stored.sh" ${releaseTag}; then
      echo "[c3-store] binary not installed - agent skipped (nothing else affected)"
      exit 0
    fi
    # ACTIVATION MUST NEVER BLOCK: every systemctl is timeout-capped, restart is --no-block.
    # the user unit must outlive login sessions on a headless VM: enable lingering (declared here, idempotent)
    SUDO=""
    for p in /usr/bin/sudo /run/wrappers/bin/sudo /usr/local/bin/sudo; do [ -x "$p" ] && SUDO="$p" && break; done
    [ -n "$SUDO" ] && timeout 15 $SUDO -n loginctl enable-linger "$(id -un)" 2>/dev/null || true
    export XDG_RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
    export DBUS_SESSION_BUS_ADDRESS="''${DBUS_SESSION_BUS_ADDRESS:-unix:path=$XDG_RUNTIME_DIR/bus}"
    # activation PATH is minimal: find systemctl by absolute path (a bare "systemctl" was not found, so the 2026-12-16
    # pin installed the new binary but left the old daemon process running), and log failures instead of hiding them
    SCTL=""
    for p in /usr/bin/systemctl /bin/systemctl /run/current-system/sw/bin/systemctl; do [ -x "$p" ] && SCTL="$p" && break; done
    if [ -z "$SCTL" ]; then echo "[c3-store] systemctl not found - daemon not restarted"; else
      timeout 15 "$SCTL" --user daemon-reload || echo "[c3-store] daemon-reload failed"
      timeout 10 "$SCTL" --user enable c3-store.service 2>/dev/null || true
      timeout 10 "$SCTL" --user restart --no-block c3-store.service || echo "[c3-store] restart failed"
    fi
    echo "[c3-store] agent deployed (${releaseTag})"
    ) || echo "[c3-store] FAILED - activation continues"
  '';
}
