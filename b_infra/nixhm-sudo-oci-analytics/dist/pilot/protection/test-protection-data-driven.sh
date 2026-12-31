#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : b_infra/nixhm-sudo-oci-analytics/src/pilot/protection/test-protection-data-driven.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-nix-homemanager-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# test-protection-data-driven.sh — verify the protection stack is fully data-driven.
#
# Asserts that load-shedder.nix, tier1-apps.nix, watchdog.nix and health-agent.nix
# read their thresholds / tier-1 lists from the consolidated cloud-data
# (config.json native.protection defaults + b_infra/nixhm-sudo-<alias>/build.json
# .protection per-VM overrides) — NOT from hardcoded Nix literals — by evaluating
# each module with a real vmName and grepping the generated script/unit text for
# the expected data-driven values.
#
# Covers PLAN-hardening-2026-07-07 §1B P1-P5 + §3B/§3C.
#
# Run:  bash test-protection-data-driven.sh
# Deps: nix-instantiate (pure eval, no build — safe on any machine incl. termux).
#
# PART 1 is a SYNTAX + DATA-FLOW test.
# PART 2 drives the shedder's UN-SHED path for real against stubbed docker /
# systemctl. It is here rather than in the stress harness because the un-shed
# path is not a pressure behaviour: it is pure shell control flow over a list
# persisted in /run, so it needs a fake docker and a scripted PSI sequence, not
# a thrashing box. The trigger side (does memory pressure actually shed?) stays
# in the stress-ng GHA harness spec in test-tier1-stress.md — never run that here.
set -euo pipefail

MODULES_DIR="$(cd "$(dirname "$0")/.." && pwd)"   # .../src/modules
cd "$MODULES_DIR"

command -v nix-instantiate >/dev/null 2>&1 || {
  # #413: on CI a skip is a lie — this tester is registered, and a registered
  # tester that exits 0 without asserting anything reads as coverage. The
  # registered-testers job installs nix; if that ever regresses, fail loudly.
  if [ -n "${GITHUB_ACTIONS:-}" ]; then
    echo "::error::test-protection-data-driven.sh: nix-instantiate missing on CI — the registered-testers job must install nix"
    exit 1
  fi
  echo "::warning::test-protection-data-driven.sh SKIP: nix-instantiate not available on this runner — the PART 1 data-driven assertions did NOT execute. Run this tester where nix is installed for a real verdict."
  echo "SKIP: nix-instantiate not available"; exit 0
}

TEST_NIX="$(mktemp --suffix=.nix -p "$MODULES_DIR")"
RENDER_NIX="$(mktemp --suffix=.nix -p "$MODULES_DIR")"
WORK="$(mktemp -d)"
trap 'rm -f "$TEST_NIX" "$RENDER_NIX"; rm -rf "$WORK"' EXIT

cat > "$TEST_NIX" <<'EOF'
let
  lib = import <nixpkgs/lib>;
  pkgs = { gawk = "/gawk-stub"; systemd = "/systemd-stub"; };
  config = {};
  ls = import ./protection/load-shedder.nix { inherit config pkgs lib; ramMB = 1024; vmName = "oci-mail"; };
  t1raw = import ./protection/tier1-apps.nix { inherit config pkgs lib; vmName = "gcp-proxy"; };
  # A VM whose EFFECTIVE tier-1 list is empty, found in the data rather than
  # named here: this used to be a hardcoded "oci-apps", which gained a tier-1
  # list on 2026-09-06 — unnoticed, because nothing ran this tester until #413.
  effT1 = v: ((cons._home_manager.vms.${v} or {}).protection or {}).tier1_services
               or (cons.native.protection.tier1_services or []);
  emptyVm = lib.findFirst (v: effT1 v == []) null (builtins.attrNames cons._home_manager.vms);
  t1emptyRaw = import ./protection/tier1-apps.nix { inherit config pkgs lib; vmName = emptyVm; };
  ha = import ./agents/health-agent.nix { inherit config pkgs lib; vmName = "oci-apps"; };
  wd = import ./protection/watchdog.nix { inherit config pkgs lib; ramMB = 1024; vmName = "oci-mail"; };
  t1 = t1raw.content;
  lsText = ls.home.file.".local/share/system-protection/load-shedder.sh".text;
  haText = ha.home.file.".local/share/system-protection/health-agent.sh".text;
  wdText = wd.home.file.".local/share/system-protection/watchdog-petter.service".text;
  wdDisk = wd.home.file.".local/share/system-protection/disk-watchdog.sh".text;
  pmText = (import ./infra/prune-maintenance.nix { vmName = "oci-mail"; } { inherit config pkgs lib; })
             .home.file.".local/share/system-protection/infra-prune-maintenance.sh".text;
  # #413: the floor the rendered scripts must carry is READ from the same
  # consolidated snapshot the modules read — never a number typed here.
  cons = builtins.fromJSON (builtins.readFile ./_cloud-data-consolidated.json);
  floor = toString (((cons._home_manager.vms."oci-mail" or {}).protection or {}).journal_retention_floor_days
            or cons.native.protection.journal_retention_floor_days);
  # Read the per-VM source of truth directly, NOT the consolidated snapshot: the
  # consolidation is regenerated by the ship pipeline, so asserting a knob is
  # *declared* has to look at the file a human edits.
  ociApps = builtins.fromJSON (builtins.readFile ../../../../nixhm-sudo-oci-apps/build.json);
  lsApps     = import ./protection/load-shedder.nix { inherit config pkgs lib; ramMB = 1024; vmName = "oci-apps"; };
  lsAppsText = lsApps.home.file.".local/share/system-protection/load-shedder.sh".text;
  # 2026-12-17 core: the crit shed stopped caddy, the MCP routers and authelia and every c3-pvt route
  # returned 502. These must stay in the declared tier-1 list (the per-VM source a human edits).
  coreNames = [ "caddy" "cloudy-all-mcp" "cloud-infra-mcp" "authelia" "authelia-redis" "wireguard-mesh" "c3-execd" ];
  has = lib.hasInfix;
  codeLines = t: builtins.filter (l: builtins.isString l && builtins.match "[[:space:]]*#.*" l == null)
                   (builtins.split "\n" t);
in {
  # ── §3C graduated shed + P4 per-VM override (oci-mail warn=30) ──────────
  # Expected list read from the consolidated data (#363: never a literal copy —
  # the literal went stale when stalwart-sorter joined oci-mail's tier-1).
  ls_tier1_oci_mail = effT1 "oci-mail" != []
    && has ''TIER1_SERVICES="${lib.concatStringsSep " " (effT1 "oci-mail")}"'' lsText;
  ls_warn_override = has "MEM_PSI_WARN=30" lsText;   # per-VM override wins over default 35
  ls_page_default  = has "MEM_PSI_PAGE=65" lsText;
  # ── §3B tier1 slice reserved memory (gcp-proxy: N svc × 48MB; N read from the data) ────
  # Read from the consolidated data, never a literal: the literal (5 svc, 240M) went stale when
  # authelia-redis joined the hub's tier-1 (#1886) and kept this tester red on main (#1898).
  t1_gcp_on        = t1raw.condition;               # gcp-proxy has tier1 → module active
  t1_empty_off     = emptyVm != null && ! t1emptyRaw.condition;  # empty tier1 → mkIf false
  t1_slice_reserve = has "MemoryMin=${toString (48 * builtins.length (effT1 "gcp-proxy"))}M" (t1.home.file.".local/share/system-protection/tier1.slice".text);
  t1_caddy_list    = has ''TIER1="${lib.concatStringsSep " " (effT1 "gcp-proxy")}"''
                       (t1.home.file.".local/share/system-protection/tier1-watchdog.sh".text);
  # ── P2 fd thresholds + P3 wg-stale (defaults) ───────────────────────────
  ha_fd_warn       = has "FD_WARN_PCT=70" haText;
  ha_fd_crit       = has "FD_CRIT_PCT=90" haText;
  ha_wg_stale      = has "WG_STALE_SECS=180" haText;
  # ── P4 watchdog disk/docker/lowmem env injection ────────────────────────
  wd_disk_warn     = has "DISK_WARN=80" wdText;
  wd_docker_fail   = has "DOCKER_FAIL_THRESHOLD=120" wdText;
  wd_lowmem_prune  = has "LOW_MEM_PRUNE_MB=50" wdText;
  # ── #413 journal retention floor, in the RENDERED scripts ───────────────
  wd_journal_floor    = has "journalctl --vacuum-time=${floor}d" wdDisk;
  # Code lines only: the rendered script's comments explain WHY --vacuum-size is banned.
  wd_no_vacuum_size   = ! lib.any (l: has "--vacuum-size" l || has "--vacuum-files" l) (codeLines wdDisk);
  wd_petter_floor_env = has "JOURNAL_FLOOR_DAYS=${floor}" wdText;
  pm_journal_floor    = has "journalctl --vacuum-time=${floor}d" pmText;
  pm_no_vacuum_size   = ! lib.any (l: has "--vacuum-size" l || has "--vacuum-files" l) (codeLines pmText);
  # ── un-shed: the crit shed must have an inverse, and it must be paced ────
  # The shed list is what makes the shed reversible; without it the recovery
  # edge can only restart docker, which is how ~40 containers stayed stopped on
  # an idle box (2026-09-09). These assert the wiring exists at all — PART 2
  # asserts it behaves.
  ls_shed_list     = has "/run/load-shedder.shed-list" lsText;
  ls_unshed_shot   = has "UNSHED: single-shot start of shed containers" lsText;
  ls_unshed_latch  = has "UNSHED FAILED" lsText;
  # The pacing knob is DECLARED per-VM on the box with the longest restore
  # queue, not silently inherited: a default nobody can see is a default nobody
  # retunes when the container count doubles.
  ls_unshed_declared = ociApps.protection ? unshed_delay_secs;
  # ── 2026-12-17: tier-1 core, parallel-wave recovery, cause snapshot ────────
  apps_core_declared = lib.all (n: builtins.elem n ociApps.protection.tier1_services) coreNames;
  apps_core_doc      = ociApps.protection ? _tier1_core_doc;
  # The rendered script protects exactly what the consolidated data says for oci-apps (and the
  # original five stay in it). The consolidated snapshot is regenerated by gen-configs after a
  # build.json change, so the script-vs-source comparison is made on the data the script reads.
  apps_script_matches_data = has ''TIER1_SERVICES="${lib.concatStringsSep " " (effT1 "oci-apps")}"'' lsAppsText;
  apps_keeps_original_five = lib.all (n: builtins.elem n (effT1 "oci-apps")) [ "ntfy" "syslog-bridge" "cloudy-c3-api" "crowdsec" "c3-public-api" ];
  ls_waves           = has "unshed_waves()" lsText && has "start_group()" lsText && has "start_in_waves()" lsText;
  ls_core_first      = has "UNSHED: wave 0 (tier-0 core first)" lsText && has "start_missing_core" lsText;
  ls_retry_once      = has "UNSHED: retrying once after the waves" lsText;
  ls_parallel_cap    = has "UNSHED_PARALLEL=" lsText && ociApps.protection ? unshed_parallel;
  ls_snapshot        = has "snapshot()" lsText && has "SNAP[" lsText
                       && has "top 10 processes by RSS" lsText && has "top 10 cgroups by memory.pressure some-avg10" lsText
                       && has "top 5 processes by CPU" lsText && has "MemAvailable_kb=" lsText && has "swap_used_kb=" lsText
                       && has "pressure/$_k:" lsText;
  ls_snapshot_edges  = has ''snapshot "WARN"'' lsText && has ''snapshot "CRIT"'' lsText && has ''snapshot "PAGE"'' lsText;
  ls_snapshot_rate   = has "SNAP_MIN_INTERVAL=60" lsText;
}
EOF

echo "== PART 1: evaluating protection modules with real vmName =="
RESULT="$(nix-instantiate --eval --strict --json "$TEST_NIX")"
echo "$RESULT" | tr ',' '\n' | sed 's/[{}"]//g'

# Fail if any assertion is false.
if echo "$RESULT" | grep -q ':false'; then
  echo "FAIL: one or more data-driven assertions were false (see above)"
  exit 1
fi
echo "PASS: all protection thresholds + tier-1 lists are data-driven from consolidated cloud-data"

# ═══════════════════════════════════════════════════════════════════════════
# PART 2 — runtime: drive crit → clear and prove the shed has an inverse.
# ═══════════════════════════════════════════════════════════════════════════
# The shed list path is a literal /run/load-shedder.shed-list inside the
# shedder, so this section needs a writable /run. It is gated rather than
# redirected because rewriting the script to test it would test a script that
# is not the one we ship.
echo
echo "== PART 2: un-shed path (stubbed docker, scripted PSI) =="

SHED_LIST=/run/load-shedder.shed-list
FIRED=/run/load-shedder.fired

# Never race a real shedder: it owns these files and this test truncates them.
if [ -e "$SHED_LIST" ] || systemctl is-active --quiet load-shedder.service 2>/dev/null; then
  echo "SKIP(runtime): a live load-shedder owns /run/load-shedder.* on this host"
  exit 0
fi
# The GHA runner is not root, so without sudo this gate used to SKIP and exit 0
# on the one host that runs the tester — every PART 2 scenario read as coverage
# while asserting nothing. Everything the shedder calls that matters is stubbed,
# so running it as root on a throwaway runner touches only /run/load-shedder.*.
RUN_AS=""
if ! ( : > "$SHED_LIST" ) 2>/dev/null; then
  if sudo -n true 2>/dev/null; then
    RUN_AS="sudo -n"
  elif [ -n "${GITHUB_ACTIONS:-}" ]; then
    echo "::error::PART 2 cannot write /run and has no sudo — the shedder scenarios would not run"
    exit 1
  else
    echo "SKIP(runtime): /run is not writable — re-run as root to exercise the un-shed loop"
    exit 0
  fi
fi
$RUN_AS rm -f "$SHED_LIST"

cat > "$RENDER_NIX" <<'EOF'
let lib = import <nixpkgs/lib>;
in (import ./protection/load-shedder.nix {
     config = {}; pkgs = {}; inherit lib; ramMB = 1024; vmName = "oci-apps";
   }).home.file.".local/share/system-protection/load-shedder.sh".text
EOF

SHEDDER="$WORK/load-shedder.sh"
# --json + jq, not --raw: nix-instantiate has no --raw (that is `nix eval`), so
# this line failed on the first CI run that ever reached it.
nix-instantiate --eval --strict --json "$RENDER_NIX" | jq -r . > "$SHEDDER"

# Tier-1 comes from the rendered script, not from a copy of the JSON in this
# test: duplicating the list here would make the test pass while the shipped
# script protects something else.
TIER1="$(sed -n 's/^TIER1_SERVICES="\([^"]*\)".*/\1/p' "$SHEDDER" | head -1)"
[ -n "$TIER1" ] || { echo "FAIL: no TIER1_SERVICES in rendered script"; exit 1; }
# Sheddable fixtures. ntfy-exporter shares a prefix with tier-1 "ntfy" on
# purpose: a prefix match instead of an equality match would wrongly protect it.
# umami/umami-db are the measured dependency pair (see COMPOSE_LABELS): "umami"
# sorts before "umami-db", so any un-shed that ignores depends_on starts the
# dependent first.
SHEDDABLE="my-ai-api agent-runner-1 ntfy-exporter agent-runner-2 umami umami-db"
# Compose labels as `docker inspect` reports them: name|project|service|depends_on.
COMPOSE_LABELS="umami|umami|umami|umami-db:service_healthy:false
umami-db|umami|umami-db|"
echo "   tier1 (from rendered script): $TIER1"
echo "   sheddable fixtures:           $SHEDDABLE"

AWK_REAL="$(command -v awk)"
FAILED=0

assert() { # $1 = description, $2... = predicate command
  local desc="$1"; shift
  if "$@"; then echo "  ok   $desc"; else echo "  FAIL $desc"; FAILED=$((FAILED + 1)); fi
}

# Scenario builder. $1 = name, $2 = newline PSI sequence, $3 = names whose
# `docker start` must fail. Leaves everything it recorded under $SCEN.
run_scenario() {
  SCEN="$WORK/$1"
  mkdir -p "$SCEN/bin"
  printf '%s\n' $2 > "$SCEN/psi-seq"
  printf '%s\n' ${3:-} | grep -v '^$' > "$SCEN/start-fails" || true
  echo 1 > "$SCEN/psi-cursor"
  : > "$SCEN/log"; : > "$SCEN/docker-calls"; : > "$SCEN/starts"
  : > "$SCEN/timeline"; : > "$SCEN/ntfy"; : > "$SCEN/systemctl-calls"
  echo 1000000 > "$SCEN/clock"
  printf '%s\n' $TIER1 $SHEDDABLE ${EXTRA_RUNNING:-} | sort > "$SCEN/running"
  cp "$SCEN/running" "$SCEN/exists"
  printf '%s\n' "$COMPOSE_LABELS" > "$SCEN/labels"
  #   SLOW_HEALTH        names that report "starting" for 2 polls after a start
  #   UNHEALTHY          names that start but report "unhealthy"
  printf '%s\n' ${SLOW_HEALTH:-} | grep -v '^$' > "$SCEN/slow-health" || true
  printf '%s\n' ${UNHEALTHY:-} | grep -v '^$' > "$SCEN/unhealthy" || true
  #   FIRST_START_DIES   names whose FIRST start exits at once (dependency not ready), second works
  printf '%s\n' ${FIRST_START_DIES:-} | grep -v '^$' > "$SCEN/first-dies" || true
  #   TIER1_DOWN=1       tier-1 containers are not running when the scenario starts
  [ -n "${TIER1_DOWN:-}" ] && { printf '%s\n' $SHEDDABLE ${EXTRA_RUNNING:-} | sort > "$SCEN/running"; }
  # Optional scenario knobs, read from the caller's environment:
  #   STATS_ROWS         `docker stats` output (unset = stats fails, ps fallback)
  #   START_FAILS        how many `systemctl start docker.service` calls fail
  #   SYSTEMD_RESTARTS=1 a failed start comes up on its own (Restart=always)
  [ -n "${STATS_ROWS:-}" ] && printf '%s\n' "$STATS_ROWS" > "$SCEN/stats"
  echo "${START_FAILS:-0}" > "$SCEN/start-fails-docker"
  [ -n "${SYSTEMD_RESTARTS:-}" ] && : > "$SCEN/systemd-restarts"
  #   PS_ALL_FAILS=1     `docker ps -a` fails
  rm -f "$SCEN/ps-all-fails"; [ -n "${PS_ALL_FAILS:-}" ] && : > "$SCEN/ps-all-fails"
  $RUN_AS rm -f "$SHED_LIST" "$FIRED"
  #   STALE_SHED_LIST    lines already in the shed-list when the shedder starts
  [ -n "${STALE_SHED_LIST:-}" ] && printf '%s\n' $STALE_SHED_LIST | $RUN_AS tee "$SHED_LIST" >/dev/null

  mk_stub() { # $1 = command name; body on stdin. Paths baked, not inherited:
              # the stubs must work regardless of how the shedder is invoked.
    { echo '#!/bin/sh'; echo "SCEN='$SCEN'"; echo "AWK_REAL='$AWK_REAL'"; cat; } > "$SCEN/bin/$1"
    chmod +x "$SCEN/bin/$1"
  }

  # The shedder reads PSI only through `awk ... /proc/pressure/<kind>`, so that
  # is the seam for feeding pressure. Every other awk call (the docker-stats
  # ordering in shed_non_tier1) is delegated to the real one — stubbing it
  # wholesale would silently change the code path under test.
  mk_stub awk <<'STUB'
case " $* " in
  *"/proc/pressure/memory"*)
    n=$(cat "$SCEN/psi-cursor")
    v=$(sed -n "${n}p" "$SCEN/psi-seq")
    # A "U" prefix means something outside the shedder (a ship, a human)
    # brought docker up long ago — so no start grace applies. "enter" is
    # removed, not set to 1µs: 1µs after boot is an age equal to the host's
    # uptime, and a GHA runner is often up <180s, so E's second episode sat in
    # GRACE, never shed, and failed CI (lint-pipeline 36704742910).
    case "$v" in U*) rm -f "$SCEN/docker-down" "$SCEN/enter"; v=${v#U} ;; esac
    # "D": docker.service died on its own (the shedder itself never stops it).
    case "$v" in D*) : > "$SCEN/docker-down"; v=${v#D} ;; esac
    if [ -z "$v" ]; then : > "$SCEN/psi-exhausted"; echo 0
    else echo $((n + 1)) > "$SCEN/psi-cursor"; echo "$v"; fi ;;
  *"/proc/pressure/"*) echo 0 ;;   # cpu/io are logged, never shed on
  *) exec "$AWK_REAL" "$@" ;;
esac
STUB

  # The shedder loops forever by design, so the scenario ends when the scripted
  # pressure runs out: SIGTERM the shell that called us. A wall-clock timeout
  # would make the assertions depend on how fast the box is.
  mk_stub sleep <<'STUB'
echo "sleep:$1" >> "$SCEN/timeline"
echo $(( $(cat "$SCEN/clock" 2>/dev/null || echo 0) + ${1:-0} )) > "$SCEN/clock"
if [ -e "$SCEN/psi-exhausted" ]; then kill -TERM "$PPID" 2>/dev/null; fi
exit 0
STUB

  mk_stub docker <<'STUB'
echo "$*" >> "$SCEN/docker-calls"
cmd="$1"; shift
case "$cmd" in
  ps)
    [ -e "$SCEN/docker-down" ] && exit 1
    case "$*" in
      "-a "*) [ -e "$SCEN/ps-all-fails" ] && exit 1; cat "$SCEN/exists" ;;
      *"{{.ID}}"*) [ -f "$SCEN/idmap" ] && cat "$SCEN/idmap" ;;
      *) cat "$SCEN/running" ;;
    esac ;;
  # `docker stats` is timeout-guarded in shed_non_tier1 because it is unreliable
  # under thrash; by default fail it so the `docker ps` fallback is exercised.
  stats) [ -f "$SCEN/stats" ] || exit 1; cat "$SCEN/stats" ;;
  stop)
    # Snapshot the persisted list at the instant the shed happens — the shedder
    # deletes it on a successful un-shed, and it is the thing under test.
    cat /run/load-shedder.shed-list >> "$SCEN/shed-list-snapshot" 2>/dev/null || true
    for c in "$@"; do
      grep -vxF "$c" "$SCEN/running" > "$SCEN/running.tmp" || true
      mv "$SCEN/running.tmp" "$SCEN/running"
    done ;;
  start)
    for c in "$@"; do
      echo "$c" >> "$SCEN/starts"
      echo "start:$c" >> "$SCEN/timeline"
      grep -qxF "$c" "$SCEN/start-fails" 2>/dev/null && exit 1
      # Exits straight away the first time (its dependency is not ready), starts the second time.
      if grep -qxF "$c" "$SCEN/first-dies" 2>/dev/null && [ "$(grep -cxF "$c" "$SCEN/starts")" -le 1 ]; then
        echo "died:$c" >> "$SCEN/timeline"; continue
      fi
      # What umami did on 2026-10-01 01:16: started while its depends_on
      # target was not up yet, failed its own DB check and exited.
      deps=$(grep "^$c|" "$SCEN/labels" | cut -d'|' -f4 | tr ',' '\n' | cut -d: -f1)
      proj=$(grep "^$c|" "$SCEN/labels" | cut -d'|' -f2)
      for d in $deps; do
        dc=$("$AWK_REAL" -F'|' -v p="$proj" -v s="$d" '$2 == p && $3 == s { print $1 }' "$SCEN/labels")
        if ! grep -qxF "$dc" "$SCEN/running" || [ -e "$SCEN/polls-$dc" ]; then
          echo "died:$c" >> "$SCEN/timeline"; continue 2
        fi
      done
      echo "$c" >> "$SCEN/running"
      grep -qxF "$c" "$SCEN/slow-health" && echo 2 > "$SCEN/polls-$c"
    done ;;
  inspect)
    [ "$1" = --format ] || exit 1
    fmt="$2"; shift 2
    rc=0
    for c in "$@"; do
      grep -qxF "$c" "$SCEN/exists" || { rc=1; continue; }
      case "$fmt" in
        *compose*)
          grep "^$c|" "$SCEN/labels" | sed 's|^|/|' | grep . || echo "/$c|||" ;;
        *State*)
          if ! grep -qxF "$c" "$SCEN/running"; then st=exited
          elif grep -qxF "$c" "$SCEN/unhealthy"; then st=unhealthy
          elif [ -e "$SCEN/polls-$c" ]; then
            n=$(($(cat "$SCEN/polls-$c") - 1)); st=starting
            if [ "$n" -le 0 ]; then rm -f "$SCEN/polls-$c"; else echo "$n" > "$SCEN/polls-$c"; fi
          elif grep -qxF "$c" "$SCEN/slow-health"; then st=healthy
          else st=running; fi
          echo "health:$c:$st" >> "$SCEN/timeline"
          echo "$st" ;;
      esac
    done
    exit $rc ;;
esac
exit 0
STUB

  # docker.service is up unless a full shed stopped it. "enter" is its
  # ActiveEnterTimestampMonotonic in usec — absent means "never", i.e. no grace.
  mk_stub systemctl <<'STUB'
echo "$*" >> "$SCEN/systemctl-calls"
now_us() { "$AWK_REAL" '{ printf "%d\n", $1 * 1000000 }' /proc/uptime; }
case "$1" in
  is-active)
    if [ -e "$SCEN/up-after-polls" ]; then
      n=$(($(cat "$SCEN/up-after-polls") - 1))
      if [ "$n" -le 0 ]; then rm -f "$SCEN/up-after-polls" "$SCEN/docker-down"; now_us > "$SCEN/enter"
      else echo "$n" > "$SCEN/up-after-polls"; fi
    fi
    [ -e "$SCEN/docker-down" ] && exit 3 ;;
  stop) [ "$2" = docker.service ] && : > "$SCEN/docker-down" ;;
  start)
    n=$(cat "$SCEN/start-fails-docker")
    if [ "$n" -gt 0 ]; then
      echo $((n - 1)) > "$SCEN/start-fails-docker"
      [ -e "$SCEN/systemd-restarts" ] && echo 2 > "$SCEN/up-after-polls"
      exit 1
    fi
    rm -f "$SCEN/docker-down"; now_us > "$SCEN/enter" ;;
  show) cat "$SCEN/enter" 2>/dev/null || echo 0 ;;
esac
exit 0
STUB

  # Simulated clock for the snapshot rate limit: the sleep stub advances it.
  mk_stub date <<'STUB'
case "$*" in *%s*) cat "$SCEN/clock" ;; *) exec /bin/date "$@" ;; esac
STUB
  # ps: fixture rows by sort key (the snapshot's top-RSS and top-CPU lists).
  mk_stub ps <<'STUB'
case "$*" in
  *-rss*)  [ -f "$SCEN/ps-rss" ] && cat "$SCEN/ps-rss" ;;
  *-pcpu*) [ -f "$SCEN/ps-cpu" ] && cat "$SCEN/ps-cpu" ;;
esac
exit 0
STUB

  mk_stub logger <<'STUB'
echo "$*" >> "$SCEN/log"
exit 0
STUB

  # Succeed so the shedder takes its normal notify path; the bodies are evidence.
  mk_stub curl <<'STUB'
echo "$*" >> "$SCEN/ntfy"
exit 0
STUB

  # 60s is a deadlock backstop, not the exit condition — the sleep stub is.
  # The group redirect silences the shell's own "Terminated" notice for the
  # SIGTERM we asked for; a stray "Terminated" in the middle of passing
  # assertions reads like a failure. A subshell would not work here: bash execs
  # it into timeout, leaving no shell inside to redirect.
  { timeout 60 $RUN_AS env PATH="$SCEN/bin:$PATH" LS_SNAP_PROC="$SCEN/proc" LS_SNAP_CGROOT="$SCEN/cg" sh "$SHEDDER" >/dev/null 2>&1 || true; } 2>/dev/null
}

log_has()  { grep -qF "$2" "$WORK/$1/log"; }
log_lacks() { ! log_has "$@"; }
log_count() { [ "$(grep -cF "$2" "$WORK/$1/log")" -eq "$3" ]; }
ntfy_has() { grep -qF "$2" "$WORK/$1/ntfy"; }
# Same multiset of names, order-independent.
# The shed list as a set: the stub snapshots the whole list at every stop.
list_is() { sort -u "$1" > "$1.u"; same_set "$1.u" "$2"; }
same_set() { [ "$(sort "$1" | tr -d ' ')" = "$(printf '%s\n' $2 | sort | tr -d ' ')" ]; }
count_lines() { [ "$(wc -l < "$1")" -eq "$2" ]; }
count_calls() { [ "$(grep -c "^$3" "$WORK/$1/docker-calls")" -eq "$2" ]; }
# Batching: starts are launched in parallel batches with a pause between BATCHES
# (not between each start). max_batch = the longest run of start lines with no
# sleep between them; every batch is followed by a pause, including the last.
max_batch() { awk '/^start:/ { n++; if (n > m) m = n } /^sleep:/ { n = 0 } END { print m + 0 }' "$WORK/$1/timeline"; }
batches_paced() { awk '/^start:/ { open = 1 } /^sleep:/ { open = 0 } END { exit open }' "$WORK/$1/timeline"; }
has_parallel_batch() { [ "$(max_batch "$1")" -ge 2 ]; }
batch_within_cap() { [ "$(max_batch "$1")" -le "$2" ]; }
first_start_is() { [ "$(head -1 "$WORK/$1/starts")" = "$2" ]; }
unshed_delay_used() { awk '/^start:/ { open = 1 } /^sleep:/ && open { sub(/^sleep:/, ""); print; open = 0 }' "$WORK/$1/timeline" | sort -u; }
# $2 occurs on a timeline line strictly before $3.
before() { awk -v a="$2" -v b="$3" '$0 == a && !sa { sa = NR } $0 == b && !sb { sb = NR } END { exit !(sa && sb && sa < sb) }' "$WORK/$1/timeline"; }
# Exact-token match, not grep -w: "-" is a word boundary, so -w would let a
# stopped ntfy-exporter satisfy an assertion about tier-1 ntfy.
never_touched() { ! tr ' ' '\n' < "$WORK/$1/docker-calls" | grep -qxF -e "$2"; }

# A crit episode that empties the box: NEED (3) breaches, then one still-high
# re-check after each stop. $1 = how many sheddable containers are running.
crit_all() { _n=$((3 + $1)); _i=0; while [ "$_i" -lt "$_n" ]; do printf '55 '; _i=$((_i + 1)); done; }
N_SHED=$(printf '%s\n' $SHEDDABLE | wc -l)
ALL="$(crit_all "$N_SHED")"

# ── A: pressure clears, every shed container comes back ───────────────────
# Three crit ticks (>= crit, < page) reach NEED, then a clear tick fires the
# recovery edge; a trailing tick exhausts the sequence and ends the run.
echo "-- scenario A: crit shed -> pressure clears -> full un-shed"
run_scenario A "$ALL 0 0" ""

assert "shed list persisted exactly the non-tier1 containers" \
  list_is "$WORK/A/shed-list-snapshot" "$SHEDDABLE"
assert "every name in the shed list got a docker start" \
  same_set "$WORK/A/starts" "$SHEDDABLE"
assert "no container was started twice" \
  count_lines "$WORK/A/starts" "$(printf '%s\n' $SHEDDABLE | wc -l)"
for t in $TIER1; do
  assert "tier-1 $t was never stopped or started" never_touched A "$t"
done
assert "starts are launched in parallel batches, each batch followed by a pause" batches_paced A
assert "more than one container is started at once (not one-by-one)" has_parallel_batch A
assert "wave 1 started the independent containers together" log_has A "UNSHED: wave 1: "
assert "umami waits for a LATER wave than umami-db" log_has A "UNSHED: wave 2: umami"
assert "nothing needed a retry in the clean case" log_lacks A "retrying once"
assert "umami-db was started before its dependent umami" before A "start:umami-db" "start:umami"
assert "no dependent died for want of its dependency" log_lacks A "UNSHED FAILED"
assert "un-shed reported success" log_has A "UNSHED: all shed containers restarted"
assert "recovery was notified loudly" ntfy_has A "RECOVERY — shed containers restarted"
assert "shed list cleared after a clean un-shed" test ! -e "$SHED_LIST"
assert "fired marker cleared after a clean un-shed" test ! -e "$FIRED"
echo "   unshed pause between batches (secs): $(unshed_delay_used A | tr '\n' ' ')"

# ── B: one container refuses to start — one shot PER EPISODE ──────────────
# Two full crit->clear cycles. The latch used to be per process lifetime, so
# the second episode refused to un-shed at all: git-proxy-api stayed down on
# oci-analytics after 2026-09-29 21:36 because an earlier episode had spent it.
# Each episode now gets one pass plus ONE retry of what failed — every shed name
# started once per episode, the failing one twice, never a third time.
echo "-- scenario B: a failed un-shed does not disarm the next episode"
run_scenario B "$ALL 0 $ALL 0 0" "agent-runner-1"

assert "the second crit cycle really did shed again" count_calls B $((N_SHED * 2 - 1)) "stop "
assert "every shed name was started once in EACH episode, the failing one twice (one retry)" \
  same_set "$WORK/B/starts" "$SHEDDABLE agent-runner-1 $SHEDDABLE agent-runner-1"
assert "the retry happened in both episodes" log_count B "retrying once after the waves: agent-runner-1" 2
assert "failure was reported, not swallowed" log_has B "UNSHED FAILED: still down: agent-runner-1"
assert "failure paged in both episodes" log_count B "UNSHED FAILED" 2
assert "the second episode was not refused by the first one's latch" \
  log_lacks B "already attempted and failed — not retrying"
assert "shed list kept for the human after a failed un-shed" $RUN_AS test -e "$SHED_LIST"

# ── C: `docker stats` under thrash names every container "--" ─────────────
# Measured on oci-analytics 2026-09-30 06:20: seven "--" rows were shed and
# persisted, and the un-shed then spent its shot on names that never existed.
echo "-- scenario C: '--' rows from docker stats are not container names"
STATS_ROWS="-- -- / --
-- -- / --
-- -- / --" run_scenario C "$ALL 0 0" ""

assert "shed list holds the real non-tier1 containers, no '--'" \
  list_is "$WORK/C/shed-list-snapshot" "$SHEDDABLE"
assert "un-shed succeeded" log_has C "UNSHED: all shed containers restarted"

# The same "--" already sitting in /run from the pre-fix shedder (oci-analytics
# has 34 of them) must not fail every un-shed until the next reboot.
echo "-- scenario C2: a stale '--' left in the shed-list by the old shedder"
STALE_SHED_LIST="-- -- umami" run_scenario C2 "$ALL 0 0" ""
assert "stale '--' did not fail the un-shed" log_has C2 "UNSHED: all shed containers restarted"
assert "'--' was never passed to docker start" never_touched C2 "--"

# ── Q: names in the shed-list that no longer name a container ──────────────
# oci-apps 2026-12-31: grist_app, filebrowser_app and nine more were renamed or
# retired after they were listed. Each un-shed "started" them, failed, paged
# UNSHED FAILED and kept the whole list for the next episode.
echo "-- scenario Q: removed or renamed containers do not fail the un-shed"
STALE_SHED_LIST="grist_app paca-postgres" run_scenario Q "$ALL 0 0" ""

assert "a gone name is never passed to docker start" never_touched Q grist_app
assert "the drop was logged" log_has Q "no such container (removed or renamed since the shed): grist_app paca-postgres"
assert "every existing shed container was started" same_set "$WORK/Q/starts" "$SHEDDABLE"
assert "un-shed reported success" log_has Q "UNSHED: all shed containers restarted"
assert "no failure page" log_lacks Q "UNSHED FAILED"
assert "the recovery post names what was dropped" ntfy_has Q "Dropped, no such container: grist_app paca-postgres."
assert "shed list cleared" test ! -e "$SHED_LIST"

echo "-- scenario Q2: after a real failure the list holds only what is still down"
STALE_SHED_LIST="grist_app" run_scenario Q2 "$ALL 0 0" "agent-runner-1"

assert "the real failure is still reported, without the gone name" log_has Q2 "UNSHED FAILED: still down: agent-runner-1 —"
assert "restored and gone names left the shed list" same_set "$SHED_LIST" "agent-runner-1"

echo "-- scenario Q3: docker cannot list containers -> nothing is dropped"
PS_ALL_FAILS=1 STALE_SHED_LIST="grist_app" run_scenario Q3 "$ALL 0 0" "grist_app"

assert "nothing dropped on a failed listing" log_lacks Q3 "dropped from the shed list"
assert "the unverified name was still tried" grep -qxF grist_app "$WORK/Q3/starts"

# ── D: the recovery the shedder starts must not be shed by its own spike ──
# Measured 2026-09-30 08:13: the single-shot start exited 1, systemd's
# Restart=always brought docker up 20s later, the shedder had already sampled
# once and latched RECOVERY FAILED — then dockerd's startup pushed memPSI to 89
# and a second SHED-PAGE stopped the daemon for good.
echo "-- scenario D: failed-then-restarted docker start, then startup pressure"
START_FAILS=1 SYSTEMD_RESTARTS=1 run_scenario D "D70 70 70 0 90 90 90 90 0 0" ""

assert "recovery waited for systemd's retry instead of latching" \
  log_has D "RECOVERY: docker.service started"
assert "no false RECOVERY FAILED" log_lacks D "RECOVERY FAILED"
assert "startup pressure was held in grace" log_has D "GRACE:"
assert "nothing was stopped, during the outage or the start grace" count_calls D 0 "stop "

# ── E: a spent recovery latch re-arms once docker is seen up again ─────────
# The first start fails for real (no systemd retry). Docker is then brought up
# from outside; the next full-shed episode must get its own recovery attempt.
echo "-- scenario E: recovery latch is per episode"
START_FAILS=1 run_scenario E "D70 70 70 0 U0 D70 70 70 0 0" ""

assert "first episode's failed start was reported" log_has E "RECOVERY FAILED"
assert "latch re-armed when docker came back" log_has E "RE-ARMED"
# Without these the recovery assertion is only as good as the fixture: a second
# episode that never shed has nothing to recover and fails for the wrong reason.
assert "second episode's pressure was counted, not graced" log_lacks E "GRACE:"
assert "second episode really was a second page episode" log_count E "SHED-PAGE:" 2
assert "second episode's recovery restarted docker" log_count E "RECOVERY: docker.service started" 1
assert "second episode was not refused" log_lacks E "restart already attempted and failed"

# ── F: a dependency that takes its time to turn healthy ───────────────────
# Started first is not enough: umami's DB check runs seconds after its start,
# so umami-db has to be HEALTHY before umami is started, not merely started.
echo "-- scenario F: dependent waits for its dependency's healthcheck"
SLOW_HEALTH="umami-db" run_scenario F "$ALL 0 0" ""

assert "umami-db's healthcheck was polled until healthy" before F "health:umami-db:starting" "health:umami-db:healthy"
assert "umami was started only after umami-db reported healthy" before F "health:umami-db:healthy" "start:umami"
assert "un-shed succeeded" log_has F "UNSHED: all shed containers restarted"

# ── G: started but unhealthy is a failure, not a success ──────────────────
# The verdict used to be "does docker ps list it right after its start" — a
# container that starts and then fails its healthcheck read as restored.
echo "-- scenario G: a container that comes up unhealthy is reported FAILED"
UNHEALTHY="agent-runner-2" run_scenario G "$ALL 0 0" ""

assert "unhealthy container reported as still down" log_has G "UNSHED FAILED: still down: agent-runner-2"
assert "its healthy peers were still all started (the unhealthy one was retried once)" same_set "$WORK/G/starts" "$SHEDDABLE agent-runner-2"

# ── H: the grist case — a container dies at once because its dependency is not up ──
# grist_app crashed during the 2026-12-17 recovery because SSO was not up yet and
# needed a manual start. The waves cannot see a dependency compose does not
# declare, so after the waves every failure is retried ONCE.
echo "-- scenario H: a container that exited on its first start is retried once"
FIRST_START_DIES="agent-runner-1" run_scenario H "$ALL 0 0" ""

assert "the failed container was started a second time" \
  same_set "$WORK/H/starts" "$SHEDDABLE agent-runner-1"
assert "the retry was logged" log_has H "UNSHED: retrying once after the waves: agent-runner-1"
assert "the retry brought it up, so the un-shed succeeded" log_has H "UNSHED: all shed containers restarted"
assert "success was reported with what was retried" ntfy_has H "Retried after the waves: agent-runner-1"
assert "no failure page" log_lacks H "UNSHED FAILED"
assert "shed list cleared after the retry succeeded" test ! -e "$SHED_LIST"

# ── I: tier-0 core goes first ──────────────────────────────────────────────
# A tier-1 name that ends up in the shed-list (a stale list, a manual stop) is
# started before every other container, in its own wave 0.
CORE1="$(printf '%s\n' $TIER1 | head -1)"
echo "-- scenario I: tier-0 core ($CORE1) is started before the dependency waves"
STALE_SHED_LIST="$CORE1" run_scenario I "$ALL 0 0" ""

assert "wave 0 names the core" log_has I "UNSHED: wave 0 (tier-0 core first): $CORE1"
assert "the core was the very first start" first_start_is I "$CORE1"
assert "the other containers still came back" log_has I "UNSHED: all shed containers restarted"

# ── J: the parallel batch is bounded ───────────────────────────────────────
# Twenty independent containers: they are all in wave 1, but never more than
# UNSHED_PARALLEL are started between two pauses.
CAP="$(sed -n 's/^UNSHED_PARALLEL=\([0-9]*\).*/\1/p' "$SHEDDER" | head -1)"
BULK="bulk-01 bulk-02 bulk-03 bulk-04 bulk-05 bulk-06 bulk-07 bulk-08 bulk-09 bulk-10 bulk-11 bulk-12 bulk-13 bulk-14 bulk-15 bulk-16 bulk-17 bulk-18 bulk-19 bulk-20"
echo "-- scenario J: twenty independent containers, at most $CAP started at once"
EXTRA_RUNNING="$BULK" run_scenario J "$(crit_all $((N_SHED + 20))) 0 0" ""

assert "every bulk container was started" \
  same_set "$WORK/J/starts" "$SHEDDABLE $BULK"
assert "batches are parallel" has_parallel_batch J
assert "no batch exceeds the declared cap ($CAP)" batch_within_cap J "$CAP"
assert "every batch is followed by a pause" batches_paced J

# ── K: docker down under pressure, restarted, tier-0 core not running ────────
# Containers are restart=no: after a full docker stop the core stays down.
# The recovery starts the missing tier-1 containers first.
echo "-- scenario K: full shed -> docker restarted -> missing tier-1 core started first"
TIER1_DOWN=1 run_scenario K "D70 70 70 0 0" ""

assert "docker was restarted" log_has K "RECOVERY: docker.service started"
assert "the missing core was announced" log_has K "tier-0 core not running after docker restart, starting first:"
for t in $TIER1; do
  assert "tier-1 $t was started by the recovery" grep -qxF "$t" "$WORK/K/starts"
done

# ── L: diagnostic snapshot — content and rate limit ─────────────────────────
# Fixtures stand in for /proc and the cgroup tree. The simulated clock advances
# by each sleep, so the rate limit is tested without waiting a minute.
WARNV="$(sed -n 's/^MEM_PSI_WARN=\([0-9]*\).*/\1/p' "$SHEDDER" | head -1)"
snap_fixtures() { # $1 = scenario dir
  mkdir -p "$1/proc/pressure" "$1/cg/system.slice"
  printf 'MemTotal:       24000000 kB\nMemFree:          300000 kB\nMemAvailable:    1500000 kB\nSwapTotal:       4000000 kB\nSwapFree:        3000000 kB\n' > "$1/proc/meminfo"
  printf 'some avg10=62.50 avg60=30.00 avg300=9.00 total=1\nfull avg10=40.00 avg60=20.00 avg300=5.00 total=1\n' > "$1/proc/pressure/memory"
  printf 'some avg10=81.00 avg60=40.00 avg300=11.00 total=1\n' > "$1/proc/pressure/cpu"
  printf 'some avg10=3.00 avg60=2.00 avg300=1.00 total=1\nfull avg10=1.00 avg60=1.00 avg300=1.00 total=1\n' > "$1/proc/pressure/io"
  : > "$1/idmap"; : > "$1/ps-rss"; : > "$1/ps-cpu"
  for i in 01 02 03 04 05 06 07 08 09 10 11 12; do
    id="$(printf '%s%s' "$i" "$(printf 'a%.0s' $(seq 1 62))")"   # 64-char id
    echo "$id ctr$i" >> "$1/idmap"
    mkdir -p "$1/cg/system.slice/docker-$id.scope"
    # ctr12 is the pressure leader, ctr01 the lowest.
    printf 'some avg10=%d.00 avg60=1.00 avg300=1.00 total=1\nfull avg10=0.00 avg60=0.00 avg300=0.00 total=1\n' "$((10#$i * 3))" > "$1/cg/system.slice/docker-$id.scope/memory.pressure"
    # RSS list: ctr12 biggest ... ctr01 smallest; 12 rows, only 10 may be logged.
    echo "$((1000 + 10#$i)) $((10#$i * 100000)) proc$i /system.slice/docker-$id.scope" >> "$1/ps-rss"
    echo "$((2000 + 10#$i)) $((10#$i * 5)) cpuproc$i /system.slice/docker-$id.scope" >> "$1/ps-cpu"
  done
  # sort -r of fixtures: the stub prints them as given, so reverse to descending
  for f in ps-rss ps-cpu; do sort -t' ' -k2 -n -r "$1/$f" > "$1/$f.tmp" && mv "$1/$f.tmp" "$1/$f"; done
}
snap_count() { grep -c "== snapshot (" "$WORK/$1/log" || true; }
snap_has()   { grep -qF "$2" "$WORK/$1/log"; }

echo "-- scenario L1: warn edge then crit breaches inside one minute -> exactly one snapshot"
mkdir -p "$WORK/L1"; snap_fixtures "$WORK/L1"
# run_scenario recreates $SCEN/bin etc. but keeps the fixture dirs it does not touch.
run_scenario L1 "$WARNV 55 55 55 0 0" ""

assert "WARN edge produced a snapshot" snap_has L1 "SNAP[WARN] == snapshot (WARN)"
assert "the three crit breaches inside one minute were rate-limited away" [ "$(snap_count L1)" -eq 1 ]
assert "the shed still happened (the snapshot does not block it)" log_has L1 "SHED-CRIT"
assert "top 10 processes by RSS section" snap_has L1 "top 10 processes by RSS"
assert "docker cgroup resolved to the container name" snap_has L1 "ctr:ctr12"
assert "biggest RSS listed" snap_has L1 "proc12"
assert "10th RSS row listed" snap_has L1 "proc03"
assert "11th RSS row NOT listed (top 10 only)" log_lacks L1 "SNAP[WARN] 1002 "
assert "top 10 cgroups by memory.pressure some-avg10 section" snap_has L1 "top 10 cgroups by memory.pressure some-avg10"
assert "highest cgroup pressure listed first" snap_has L1 "36.00 ctr:ctr12"
assert "lowest cgroup pressure cut off" log_lacks L1 "3.00 ctr:ctr01"
assert "top 5 by CPU section" snap_has L1 "top 5 processes by CPU"
assert "5th CPU row listed" snap_has L1 "cpuproc08"
assert "6th CPU row not listed" log_lacks L1 "cpuproc07"
assert "MemAvailable logged" snap_has L1 "MemAvailable_kb=1500000"
assert "swap used logged (SwapTotal - SwapFree)" snap_has L1 "swap_used_kb=1000000"
assert "memory PSI logged" snap_has L1 "pressure/memory: some avg10=62.50"
assert "cpu PSI logged" snap_has L1 "pressure/cpu: some avg10=81.00"
assert "io PSI logged" snap_has L1 "pressure/io: some avg10=3.00"

echo "-- scenario L2: two crit breaches more than a minute apart -> two snapshots"
mkdir -p "$WORK/L2"; snap_fixtures "$WORK/L2"
run_scenario L2 "55 0 0 0 0 0 0 55 0 0" ""

assert "both breaches produced a snapshot once the interval had passed" [ "$(snap_count L2)" -eq 2 ]
assert "snapshots are tagged with their trigger" snap_has L2 "SNAP[CRIT] == snapshot (CRIT)"

# ── M..P: the shed order (#2340) ───────────────────────────────────────────
# One container per stop, lowest tier first, stop as soon as pressure is below
# crit, never docker, never tier-1. Each property has a mutant that must break it.
RENDERED="$SHEDDER"
sed 's/^TIER2_SERVICES="[^"]*"/TIER2_SERVICES="agent-runner-1 my-ai-api"/' "$RENDERED" > "$WORK/tiers.sh"
stops() { grep '^stop ' "$WORK/$1/docker-calls" | sed 's/^stop //'; }
one_per_stop()  { ! stops "$1" | grep -q ' '; }
tier2_last()    { [ "$(stops "$1" | tail -n 2 | sort | tr '\n' ' ')" = "agent-runner-1 my-ai-api " ]; }
docker_stopped() { grep -qE '^stop (docker|.* docker)' "$WORK/$1/systemctl-calls"; }
ntfy_count()    { [ "$(grep -c -- "$2" "$WORK/$1/ntfy")" -eq "$3" ]; }

shed_checks() { # $1 = shedder script, $2 = scenario prefix
  SHEDDER="$1"
  run_scenario "${2}M" "$ALL 0 0" ""
  run_scenario "${2}N" "55 55 55 55 30 0 0" ""
  run_scenario "${2}O" "$(for i in $(seq 1 $((3 + N_SHED))); do printf '70 '; done)0 0" ""
  SHEDDABLE_SAVE="$SHEDDABLE"; SHEDDABLE=""
  run_scenario "${2}P" "70 70 70 70 70 70 70 70 70 0 0" ""
  SHEDDABLE="$SHEDDABLE_SAVE"
  SHEDDER="$RENDERED"
}
shed_ok() { # prints nothing; 0 when every property holds
  one_per_stop "${1}M" && tier2_last "${1}M" && [ "$(stops "${1}N" | wc -l)" -eq 2 ] \
    && ! docker_stopped "${1}O" && ! docker_stopped "${1}P" \
    && [ "$(stops "${1}O" | wc -l)" -eq "$N_SHED" ] && ntfy_count "${1}P" "nothing left to shed" 1
}

echo "-- scenarios M-P: shed order, one at a time, never docker"
shed_checks "$WORK/tiers.sh" ""
assert "the unmutated script holds every property the mutants are judged on" shed_ok ""
assert "one container per docker stop" one_per_stop M
assert "tier 2 goes only after every lower-tier container" tier2_last M
assert "shedding stops as soon as pressure is below crit (2 of $N_SHED)" [ "$(stops N | wc -l)" -eq 2 ]
assert "page level never stops docker.service" test -z "$(grep '^stop docker' "$WORK/O/systemctl-calls")"
assert "page level stops every sheddable container, one by one" [ "$(stops O | wc -l)" -eq "$N_SHED" ]
for t in $TIER1; do assert "page level never touched tier-1 $t" never_touched O "$t"; done
assert "nothing left to shed: one alert for the whole episode" ntfy_count P "nothing left to shed" 1
assert "nothing left to shed: docker is not stopped" test -z "$(grep '^stop docker' "$WORK/P/systemctl-calls")"

mutant() { # $1 = name, $2 = sed expression
  sed "$2" "$WORK/tiers.sh" > "$WORK/mut-$1.sh"
  if cmp -s "$WORK/tiers.sh" "$WORK/mut-$1.sh"; then echo "  FAIL mutant $1 changed nothing"; FAILED=$((FAILED + 1)); return; fi
  shed_checks "$WORK/mut-$1.sh" "mut-$1-"
  if shed_ok "mut-$1-"; then echo "  FAIL mutant $1 survived"; FAILED=$((FAILED + 1)); else echo "  ok   mutant $1 is caught"; fi
}
mutant no-recheck   's/&& break$/\&\& :/'
mutant tier-order   's/echo \$_low \$_mid/echo $_mid $_low/'
mutant stops-docker 's/if shed_non_tier1; then/systemctl stop docker.service; if shed_non_tier1; then/'
mutant alert-repeat 's/nothing_alerted=1/nothing_alerted=0/'

$RUN_AS rm -f "$SHED_LIST" "$FIRED"

if [ "$FAILED" -ne 0 ]; then
  # The shedder's own log is the only thing that says WHY; without it the
  # previous failure needed a local re-render to diagnose.
  for l in "$WORK"/*/log; do sed "s|^|   ${l%/log}: |; s|$WORK/||" "$l"; done | grep -v 'breach' || true
  echo "FAIL: $FAILED runtime assertion(s) failed — the shed has no working inverse"
  exit 1
fi
echo "PASS: shed is reversible, core-first, wave-parallel with one retry, one shot per episode, snapshotted (rate-limited), and does not shed its own recovery"
