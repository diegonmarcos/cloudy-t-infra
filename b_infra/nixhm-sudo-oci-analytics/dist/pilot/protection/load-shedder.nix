# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : b_infra/nixhm-sudo-oci-analytics/src/pilot/protection/load-shedder.nix
# ║   Engine : 1_cicd/src/scripts/cloud-ship-nix-homemanager-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# protection/load-shedder.nix — memory-pressure load shedder
#
# Guarantees the VM never freezes and WireGuard never goes dark.
#
# A long-running, OOM-immune daemon (in connectivity.slice with WG/SSH, so it
# is itself never starved) watches kernel PSI (Pressure Stall Information).
# When the box is about to thrash itself to death it SHEDS container load in
# GRADUATED steps. It NEVER stops docker itself and never stops a tier-1 app (#2340):
#
#   PSI ≥ warn:  notify health_resources (no action)
#   PSI ≥ crit × N: stop sheddable containers ONE AT A TIME, lowest tier first
#                (tier 3, then tier 2; biggest first inside a tier), re-reading
#                memory PSI after each stop, until it is below crit
#   PSI ≥ page × N: the same, announced at page level
#   nothing left to shed: one error alert per episode, no action
#
# Tiers come from the consolidated protection block: tier1_services (never
# stopped), tier2_services, and everything else (tier3_services or unlisted).
#
# It does NOT reboot (watchdog-petter's reboot-loop bug).
#
# On the RECOVERY edge (pressure demonstrably cleared) it makes ONE attempt to
# start docker.service if a full shed had stopped it, notifies loudly either
# way, and never retries — see the block itself for the authorization and the
# two oci-analytics outages that motivated it. Restoring shed CONTAINERS is
# still `build.sh ship`; this only undoes the shedder's own `systemctl stop`.
# Tier-1 services configured per VM in the consolidated protection block.
#
# Recovery (2026-12-17): the un-shed no longer starts containers one by one.
# Order: (0) tier-0 core (shed-list entries that are tier-1) first, then the rest
# in dependency WAVES (a wave = containers whose in-list dependencies are all in
# earlier waves), each wave started in bounded parallel batches
# (unshed_parallel at once, each waiting for healthy up to unshed_ready_wait_secs);
# after the waves every container that failed is retried ONCE (the grist case:
# it exited because SSO was not up yet), then the final state goes to ntfy.
# Still single-shot per episode, loud either way, no restart policy.
#
# Cause capture (2026-12-17): on the WARN edge and on every CRIT/PAGE breach the
# shedder writes a diagnostic snapshot to the journal (tag load-shedder, lines
# prefixed SNAP[...]): top 10 processes by RSS with container name, top 10 cgroups
# by memory.pressure some-avg10, top 5 by CPU, MemAvailable, swap used and
# /proc/pressure/{memory,cpu,io}. Rate-limited to one per snapshot_min_interval_secs.
#
# P4: thresholds are data-driven from the consolidated cloud-data
# (config.json native.protection defaults + b_infra/nixhm-sudo-<alias>/build.json
# .protection per-VM overrides) — never hardcoded in this file.
{ config, pkgs, lib, ramMB, vmName, ... }:

let
  # Data-driven thresholds from the consolidated cloud-data (P4). Single source
  # of truth: config.json native.protection (defaults) + b_infra/nixhm-sudo-<alias>/
  # build.json .protection (per-VM overrides), emitted by 9_others into
  # native.protection and _home_manager.vms.<vmName>.protection respectively.
  # builtins.fromJSON reads at build time → baked into script; redeploy to change.
  consolidated = builtins.fromJSON (builtins.readFile ../_cloud-data-consolidated.json);
  defaults     = consolidated.native.protection or {};
  vmConf       = (consolidated._home_manager.vms.${vmName} or {}).protection or {};
  # Per-VM override wins over default; safe fallback if both absent.
  cfg          = key: fallback: vmConf.${key} or (defaults.${key} or fallback);

  memPsiWarn   = cfg "mem_psi_warn"  35;    # notify only
  # Consecutive samples at or above warn before the WARN is posted, and consecutive samples below it before the
  # episode ends. A single spike (a docker pull, a disk scan) is not pressure: 20 samples x 15 s = 5 minutes.
  warnNeedSamples = cfg "warn_need_samples" 20;
  memPsiCrit   = cfg "mem_psi_crit"  50;    # shed non-tier1
  memPsiPage   = cfg "mem_psi_page"  65;    # shed everything
  interval     = cfg "interval_secs" 15;
  backoff      = cfg "backoff_secs"  120;
  needBreaches = cfg "need_breaches" 3;
  # Pause between each `docker start` when un-shedding. Restoring forty
  # containers at once is itself a load spike, and re-entering pressure
  # immediately after recovering from it is the flap this avoids.
  unshedDelaySecs = cfg "unshed_delay_secs" 5;
  # Longest wait, per container, for a just-started shed container to report
  # healthy (or running, if it has no healthcheck) before the next one starts.
  # A dependent started before its dependency is up dies on its own startup
  # check: on 2026-10-01 01:16 umami was started 14s before umami-db, failed
  # "Can't reach database server", and the single shot was spent.
  unshedReadyWaitSecs = cfg "unshed_ready_wait_secs" 120;
  # Containers started at once inside a wave. Restoring seventy at once is a
  # load spike of its own; a batch of this size is started, waited for, then
  # the next one (unshedDelaySecs apart).
  unshedParallel = cfg "unshed_parallel" 8;
  # Diagnostic snapshot rate limit (seconds between two snapshots).
  snapMinInterval = cfg "snapshot_min_interval_secs" 60;
  # Seconds after docker.service enters active during which pressure is NOT
  # counted toward a shed, and the longest the recovery start waits for docker
  # to come up. dockerd's own startup (containerd boot + live-restore reattach)
  # peaks near 510M on a 954M box; on 2026-09-30 that alone drove memPSI to 89
  # and the shedder stopped the daemon it had restarted 32 seconds earlier.
  dockerStartGraceSecs = cfg "docker_start_grace_secs" 180;
  # Post-activation arm check (load-shedder-arm-check.sh): how many times to
  # ask systemctl, how long each answer may take, and the pause between. A
  # 1-CPU box under load answers slowly; 10s was too short on 2026-10-01.
  armCheckAttempts    = cfg "arm_check_attempts" 4;
  armCheckTimeoutSecs = cfg "arm_check_timeout_secs" 15;
  armCheckPauseSecs   = cfg "arm_check_pause_secs" 5;

  # Tier-1 services that survive graduated shed (stopped only on page-level).
  tier1Services = cfg "tier1_services" [];
  tier1List     = builtins.concatStringsSep " " tier1Services;
  # Stopped only after every lower-tier container is gone.
  tier2List     = builtins.concatStringsSep " " (cfg "tier2_services" []);
  # Pause between one stop and the pressure re-check (PSI avg10 needs to move).
  shedSettleSecs = cfg "shed_settle_secs" 20;

  # ntfy routing (data-driven): base URL + topic. §4A structured event body.
  ntfyBase  = consolidated.native.monitoring.ntfy_base or "https://rss.diegonmarcos.com";
  ntfyTopic = cfg "ntfy_topic" "health_resources";
  # errors only: a recovery is published here (tagged from-<ntfyTopic>), never to the alert topic.
  ntfyInfoTopic = cfg "ntfy_info_topic" "alert_resolve";

  # MEMORY PSI IS THE ONLY SHED TRIGGER.
  # INCIDENT 2026-07-02, THREE false sheds proved cpu/io gates unusable on
  # build hosts. cpu/io still LOGGED for observability; never shed.
in {
  home.file.".local/share/system-protection/load-shedder.sh" = {
    executable = true;
    text = ''
      #!/bin/sh
      # Load shedder — graduated memory-pressure protection.
      # MEMORY-PSI-ONLY trigger (cpu/io logged, never shed — three false sheds 2026-07-02).
      # P1: notifies ntfy on every action (shed/warn/recovery).
      # Phase 2: graduated response — warn → shed one container at a time (tier 3, then 2).
      # Tier-1 services (from consolidated protection block) and docker are never stopped.
      MEM_PSI_WARN=${toString memPsiWarn}
      MEM_PSI_CRIT=${toString memPsiCrit}
      MEM_PSI_PAGE=${toString memPsiPage}
      INTERVAL=${toString interval}
      BACKOFF=${toString backoff}
      NEED=${toString needBreaches}
      WARN_NEED=${toString warnNeedSamples}
      NTFY_INFO_TOPIC="${ntfyInfoTopic}"
      DOCKER_START_GRACE=${toString dockerStartGraceSecs}
      UNSHED_READY_WAIT=${toString unshedReadyWaitSecs}
      UNSHED_PARALLEL=${toString unshedParallel}
      UNSHED_DELAY=${toString unshedDelaySecs}
      SNAP_MIN_INTERVAL=${toString snapMinInterval}
      # Test seams only (default to the real /proc and cgroup root).
      SNAP_PROC="''${LS_SNAP_PROC:-/proc}"
      SNAP_CGROOT="''${LS_SNAP_CGROOT:-/sys/fs/cgroup}"
      TIER1_SERVICES="${tier1List}"    # space-separated container names to protect
      TIER2_SERVICES="${tier2List}"    # shed only after the lower tier
      SHED_SETTLE=${toString shedSettleSecs}
      NTFY_TOPIC="${ntfyTopic}"        # data-driven topic (default health_resources)
      NTFY_BASE="${ntfyBase}"          # public-edge fallback base
      VM="${vmName}"  # #2198 declared peer id

      # $1 = cpu|memory|io, $2 = some|full — integer part of avg10, 0 if unavailable
      psi_avg10() {
        awk -F'avg10=' -v kind="$2" '$1 ~ "^"kind { split($2, a, " "); print a[1]; exit }' \
          "/proc/pressure/$1" 2>/dev/null || echo 0
      }

      # Seconds since docker.service last entered active; huge if it never did.
      docker_age() {
        _enter=$(systemctl show -p ActiveEnterTimestampMonotonic --value docker.service 2>/dev/null)
        [ "''${_enter:-0}" -gt 0 ] 2>/dev/null || { echo 999999; return; }
        awk -v e="$_enter" '{ printf "%d\n", $1 - e / 1000000 }' /proc/uptime
      }

      # Group shed containers into start WAVES. `docker start` knows nothing of
      # compose's depends_on, so the order comes from compose's own labels
      # (service names, scoped to the project). Output: one line per wave, names
      # space-separated. Wave 1 holds containers with no in-list dependency, wave
      # 2 those depending only on wave 1, and so on; a dependency cycle cannot be
      # layered, so its members share the last wave. Names docker cannot inspect
      # go in a final wave, still in the list, so they keep their start attempt
      # and their FAILED verdict. Within a wave nothing depends on anything else
      # in it, so a wave can be started in parallel.
      unshed_waves() {
        _known=$(docker inspect --format '{{.Name}}|{{index .Config.Labels "com.docker.compose.project"}}|{{index .Config.Labels "com.docker.compose.service"}}|{{index .Config.Labels "com.docker.compose.depends_on"}}' "$@" 2>/dev/null \
          | awk -F'|' '
              { sub(/^\//, "", $1); n[NR] = $1; p[NR] = $2; d[NR] = $4; if ($3 != "") svc[$2 "/" $3] = $1 }
              END {
                for (i = 1; i <= NR; i++) {
                  m = split(d[i], dl, ",")
                  for (j = 1; j <= m; j++) {
                    split(dl[j], f, ":"); k = p[i] "/" f[1]
                    if ((k in svc) && svc[k] != n[i]) need[i] = need[i] " " svc[k]
                  }
                }
                left = NR; round = 0
                while (left > 0) {
                  round++; np = 0
                  for (i = 1; i <= NR; i++) {
                    if (i in done) continue
                    ok = 1; m = split(need[i], r, " ")
                    for (j = 1; j <= m; j++) if (!(r[j] in up)) ok = 0
                    if (ok) pick[++np] = i
                  }
                  # A dependency cycle cannot be layered; the rest share this wave.
                  if (np == 0) for (i = 1; i <= NR; i++) if (!(i in done)) pick[++np] = i
                  line = ""
                  for (q = 1; q <= np; q++) { i = pick[q]; done[i] = 1; left--; line = line " " n[i] }
                  for (q = 1; q <= np; q++) up[n[pick[q]]] = 1
                  print substr(line, 2)
                }
              }')
        printf '%s\n' "$_known"
        _unk=""
        for _c in "$@"; do
          printf '%s\n' "$_known" | tr ' ' '\n' | grep -qxF -e "$_c" || _unk="$_unk $_c"
        done
        [ -n "$_unk" ] && printf '%s\n' "''${_unk# }"
        return 0
      }

      # 0 once a just-started container is healthy (or running, if it has no
      # healthcheck); 1 if it exits, turns unhealthy, or the wait runs out.
      wait_ready() {
        _w=0
        while :; do
          case "$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$1" 2>/dev/null)" in
            healthy|running) return 0 ;;
            starting|created|restarting) ;;
            *) return 1 ;;
          esac
          [ "$_w" -ge "$UNSHED_READY_WAIT" ] && return 1
          sleep 5; _w=$((_w + 5))
        done
      }

      # Start the names in $1 with at most UNSHED_PARALLEL in flight: a batch is
      # launched in the background, waited for (each member bounded by
      # wait_ready's UNSHED_READY_WAIT), then the next batch after UNSHED_DELAY.
      # Names that fail to start or never turn healthy are appended to $_failf.
      start_group() {
        _inflight=0
        for _c in $1; do
          { docker start "$_c" >/dev/null 2>&1 && wait_ready "$_c"; } || echo "$_c" >> "$_failf" &
          _inflight=$((_inflight + 1))
          if [ "$_inflight" -ge "$UNSHED_PARALLEL" ]; then
            wait; _inflight=0; sleep "$UNSHED_DELAY"
          fi
        done
        wait
        [ "$_inflight" -gt 0 ] && sleep "$UNSHED_DELAY"
        return 0
      }

      # Split the shed-list names in $@ into those that still name a container
      # ($_present) and those that do not ($_gone). A shed entry can outlive its
      # container: a deploy renames it or a retirement removes it (oci-apps
      # 2026-12-31: 11 such names). `docker start` can never succeed on one, so
      # counting it as a failure pages for nothing and keeps the list for good.
      # If docker cannot list its containers, keep every name.
      split_gone() {
        _present=""; _gone=""
        if _all=$(timeout 30 docker ps -a --format '{{.Names}}' 2>/dev/null) && [ -n "$_all" ]; then
          for _c in "$@"; do
            if printf '%s\n' "$_all" | grep -qxF -e "$_c"; then _present="$_present $_c"; else _gone="$_gone $_c"; fi
          done
        else
          _present="$*"
        fi
      }

      # Start the shed-list in order: core first, then dependency waves.
      # $@ = names. Failures land in $_failf. $1-style wave log lines are what
      # an operator reads to see the order.
      start_in_waves() {
        _core=""; _rest=""
        for _c in "$@"; do
          _is_core=false
          for _t in $TIER1_SERVICES; do [ "$_c" = "$_t" ] && _is_core=true && break; done
          if "$_is_core"; then _core="$_core $_c"; else _rest="$_rest $_c"; fi
        done
        if [ -n "$_core" ]; then
          logger -t load-shedder "UNSHED: wave 0 (tier-0 core first):$_core"
          start_group "$_core"
        fi
        if [ -n "$_rest" ]; then
          _wn=0
          # shellcheck disable=SC2086
          unshed_waves $_rest > /run/load-shedder.waves.$$ 2>/dev/null || true
          while IFS= read -r _wave; do
            [ -n "$_wave" ] || continue
            _wn=$((_wn + 1))
            logger -t load-shedder "UNSHED: wave $_wn: $_wave"
            start_group "$_wave"
          done < /run/load-shedder.waves.$$
          rm -f /run/load-shedder.waves.$$ 2>/dev/null || true
        fi
        return 0
      }

      # Tier-1 containers that exist but are not running (after a full shed and
      # the docker restart, restart=no containers stay down). Started first,
      # in parallel; reported in the recovery ntfy. Echoes the names it started.
      start_missing_core() {
        _mc=""
        for _t in $TIER1_SERVICES; do
          case "$(docker inspect --format '{{.State.Status}}' "$_t" 2>/dev/null)" in
            running|restarting|"") ;;
            *) _mc="$_mc $_t" ;;
          esac
        done
        if [ -n "$_mc" ]; then
          logger -t load-shedder "RECOVERY: tier-0 core not running after docker restart, starting first:$_mc"
          _failf=/run/load-shedder.unshed-failed.$$; : > "$_failf"
          start_group "$_mc"
          _mc_fail=$(sort -u "$_failf" | tr '\n' ' '); rm -f "$_failf"
          [ -n "$_mc_fail" ] && logger -p daemon.err -t load-shedder "RECOVERY: tier-0 core failed to start: $_mc_fail"
        fi
        return 0
      }

      # Diagnostic snapshot to the journal (tag load-shedder, lines SNAP[reason]).
      # The 2026-12-17 04:36 spike had no per-process history, so its cause is
      # unknown; this is the record the next one leaves. Rate-limited: at most
      # one per SNAP_MIN_INTERVAL seconds, so a long breach cannot flood.
      # Resolves docker cgroups to container names (last field of each line).
      snap_resolve() {
        awk -v map="$_snap_map" '
          BEGIN { n = split(map, ml, "\n"); for (i = 1; i <= n; i++) { split(ml[i], f, " "); if (f[1] != "") { k++; id[k] = f[1]; nm[k] = f[2] } } }
          { cg = $NF; name = cg
            for (i = 1; i <= k; i++) if (index(cg, id[i])) { name = "ctr:" nm[i]; break }
            $NF = name; print }'
      }
      snapshot() {
        _snow=$(date +%s)
        if [ -n "''${snap_last:-}" ] && [ $((_snow - snap_last)) -lt "$SNAP_MIN_INTERVAL" ]; then
          return 0
        fi
        snap_last=$_snow
        _snap_why="$1"
        _snap_map=$(timeout 3 docker ps --no-trunc --format '{{.ID}} {{.Names}}' 2>/dev/null)
        {
          echo "== snapshot ($_snap_why) memPSI=''${MEM} cpuPSI=''${CPU} ioPSI=''${IO} =="
          echo "-- top 10 processes by RSS: pid rss_kb comm container-or-cgroup"
          ps -eo pid=,rss=,comm=,cgroup= --sort=-rss 2>/dev/null | head -n 10 | snap_resolve
          echo "-- top 10 cgroups by memory.pressure some-avg10: avg10 container-or-cgroup"
          _pf=$(find "$SNAP_CGROOT" -maxdepth 4 -name memory.pressure 2>/dev/null)
          if [ -n "$_pf" ]; then
            # shellcheck disable=SC2086
            awk '/^some/ { for (i = 1; i <= NF; i++) if ($i ~ /^avg10=/) { v = $i; sub(/^avg10=/, "", v); printf "%s %s\n", v, FILENAME } }' $_pf \
              | sort -rn | head -n 10 | sed 's#/memory.pressure$##' | snap_resolve
          fi
          echo "-- top 5 processes by CPU: pid pcpu comm container-or-cgroup"
          ps -eo pid=,pcpu=,comm=,cgroup= --sort=-pcpu 2>/dev/null | head -n 5 | snap_resolve
          echo "-- memory"
          grep -E '^(MemTotal|MemAvailable|SwapTotal|SwapFree):' "$SNAP_PROC/meminfo" 2>/dev/null \
            | awk '{ v[$1] = $2 } END { printf "MemAvailable_kb=%s MemTotal_kb=%s swap_used_kb=%d\n", v["MemAvailable:"], v["MemTotal:"], v["SwapTotal:"] - v["SwapFree:"] }'
          for _k in memory cpu io; do
            echo "pressure/$_k: $(tr '\n' ' ' < "$SNAP_PROC/pressure/$_k" 2>/dev/null)"
          done
        } 2>/dev/null | while IFS= read -r _l; do logger -t load-shedder "SNAP[$_snap_why] $_l"; done
        return 0
      }

      # P1/§4A: notify ntfy — try WG-direct first (10.0.0.6=oci-apps:8090), then
      # public edge. Topic + base are data-driven ($NTFY_TOPIC/$NTFY_BASE). Body is
      # a structured event (source/severity/host/service) so the future §4A broker
      # can route it; today it lands on the configured topic.
      # $1=priority(1-5) $2=severity(info|warn|crit|page) $3=title $4=body
      ntfy_send() {
        _prio="$1"; _sev="$2"; _title="$3"; _body="$4"
        _event="source=load-shedder severity=$_sev host=$VM service=docker | $_body"
        _sent=false
        # severity info = a recovery: the info topic, tagged so Cloud Chat still resolves the error post
        _topic="$NTFY_TOPIC"; _tags="shedder,$VM"
        if [ "$_sev" = info ]; then _topic="$NTFY_INFO_TOPIC"; _tags="white_check_mark,from-$NTFY_TOPIC,shedder,$VM"; fi
        for _url in "http://10.0.0.6:8090/$_topic" "$NTFY_BASE/$_topic"; do
          if curl -sf --max-time 5 -X POST "$_url" \
               -H "Title: [$VM] $_title" \
               -H "Priority: $_prio" \
               -H "Tags: $_tags" \
               -d "$_event" >/dev/null 2>&1; then
            _sent=true; break
          fi
        done
        # If ntfy is unreachable (e.g. we just shed docker on oci-apps), log it — not fatal.
        "$_sent" || logger -p daemon.warn -t load-shedder "ntfy notify failed (non-fatal): [$_title] $_body"
      }

      # Sheddable running containers, in stop order: the lowest tier (tier 3 and
      # anything unlisted) first, then tier 2; biggest memory first inside a tier.
      # Tier-1 is never listed. Ordering by size is best-effort via a
      # timeout-guarded `docker stats` (heavy under thrash); on failure the plain
      # `docker ps` order is used.
      shed_candidates() {
        _running=$(timeout 5 docker stats --no-stream --format '{{.Name}} {{.MemUsage}}' 2>/dev/null \
                   | sort -k2 -h -r | awk '$1 != "--" {print $1}')
        # `docker stats` prints "--" as the NAME of any container whose stats
        # it cannot collect — which under thrash is all of them. On 2026-09-30
        # 06:20 seven "--" rows were shed instead of real containers, landed in
        # the shed-list, and the UNSHED that followed reported "--" as still
        # down and spent its single shot on containers that never existed.
        [ -z "$_running" ] && _running=$(timeout 30 docker ps --format '{{.Names}}' 2>/dev/null || echo "")
        _low=""; _mid=""
        for _c in $_running; do
          _tier=3
          for _t in $TIER2_SERVICES; do [ "$_c" = "$_t" ] && _tier=2 && break; done
          for _t in $TIER1_SERVICES; do [ "$_c" = "$_t" ] && _tier=1 && break; done
          case "$_tier" in
            3) _low="$_low $_c" ;;
            2) _mid="$_mid $_c" ;;
          esac
        done
        echo $_low $_mid
      }

      # Stop sheddable containers one at a time, re-checking memory PSI after
      # each, until it is below crit or nothing is left. 0 = stopped something
      # (names in $SHED_STOPPED), 1 = nothing to stop.
      shed_non_tier1() {
        SHED_STOPPED=""
        _cands=$(shed_candidates)
        [ -n "$_cands" ] || return 1
        for _c in $_cands; do
          # Persist WHAT was shed, before the stop: without this the crit shed has
          # no inverse (2026-09-09: forty containers stayed down on an idle box).
          # Appended — a second shed before recovery must not orphan the first.
          printf '%s\n' "$_c" >> /run/load-shedder.shed-list 2>/dev/null || true
          logger -t load-shedder "SHED-STOP: $_c (tier-1 kept: $TIER1_SERVICES)"
          docker stop "$_c" >/dev/null 2>&1 || true
          SHED_STOPPED="$SHED_STOPPED $_c"
          sleep "$SHED_SETTLE"
          _m=$(psi_avg10 memory some); _m=''${_m%%.*}
          [ "''${_m:-0}" -lt "$MEM_PSI_CRIT" ] && break
        done
        return 0
      }

      logger -t load-shedder "armed: warn>=${toString memPsiWarn}% crit>=${toString memPsiCrit}% page>=${toString memPsiPage}% tier1=[${tier1List}]"

      breaches_crit=0
      breaches_page=0
      shed_level=0   # 0=normal 1=shed at crit 2=shed at page
      nothing_alerted=0  # one "nothing left to shed" alert per episode
      warn_samples=0
      calm_samples=0

      while :; do
        CPU=$(psi_avg10 cpu some);    CPU_I=''${CPU%%.*}; CPU_I=''${CPU_I:-0}
        MEM=$(psi_avg10 memory some); MEM_I=''${MEM%%.*}; MEM_I=''${MEM_I:-0}
        IO=$(psi_avg10 io full);      IO_I=''${IO%%.*};  IO_I=''${IO_I:-0}

        # The single-shot latches are per EPISODE, not per process lifetime.
        # recovery_failed exists so a docker that cannot start is not retried
        # in a loop; once docker is observed active again (systemd's own
        # Restart=always, or a ship) that condition is gone, and keeping the
        # latch only guarantees the next full shed is permanent — which is how
        # oci-analytics stayed dark after 2026-09-30 08:14.
        if [ "''${recovery_failed:-0}" -ne 0 ] && systemctl is-active --quiet docker.service; then
          recovery_failed=0
          logger -t load-shedder "RE-ARMED: docker.service is active again — recovery latch cleared"
        fi

        # ── Warn level (no action, just notify) ───────────────────────────
        if [ "$MEM_I" -ge "$MEM_PSI_WARN" ]; then
          warn_samples=$((warn_samples + 1)); calm_samples=0
        else
          calm_samples=$((calm_samples + 1)); warn_samples=0
        fi
        # the episode ends only after a sustained calm, so a box hovering at the threshold is reported once
        if [ "$calm_samples" -ge "$WARN_NEED" ]; then warned=0; fi

        if [ "$MEM_I" -ge "$MEM_PSI_WARN" ] && [ "$MEM_I" -lt "$MEM_PSI_CRIT" ] && [ "$shed_level" -eq 0 ]; then
          logger -t load-shedder "WARN: memPSI=''${MEM} (threshold=$MEM_PSI_WARN)"
          # Notify once per episode, and only after WARN_NEED consecutive samples. Without the latch a box
          # that sits in the warn band re-notifies every loop tick: gcp-proxy
          # at 42% memPSI for a day produced 2699 ntfy->email messages in
          # Cloud-Infra/Health/Checks/health_resources (2026-09-02), which
          # then made the phone mail client crawl. Re-arms after a sustained calm above.
          # the diagnostic snapshot is taken at the edge (journal only); the post waits for sustained pressure
          if [ "$warn_samples" -eq 1 ] && [ "''${warned:-0}" -eq 0 ]; then snapshot "WARN"; fi
          if [ "''${warned:-0}" -eq 0 ] && [ "$warn_samples" -ge "$WARN_NEED" ]; then
            warned=1
            ntfy_send 3 "warn" "Memory pressure WARN" "memPSI=''${MEM}% cpuPSI=''${CPU}% ioPSI=''${IO}% (for $warn_samples samples)"
          fi
        fi

        # ── Crit level: track breaches ────────────────────────────────────
        # Pressure inside the docker start grace window is docker starting,
        # not demand: counting it makes the shedder undo its own recovery.
        if [ "$MEM_I" -ge "$MEM_PSI_CRIT" ] && [ "$(docker_age)" -lt "$DOCKER_START_GRACE" ]; then
          breaches_crit=0; breaches_page=0
          logger -t load-shedder "GRACE: memPSI=''${MEM} not counted — docker.service started <''${DOCKER_START_GRACE}s ago"
        elif [ "$MEM_I" -ge "$MEM_PSI_CRIT" ] && [ "$MEM_I" -lt "$MEM_PSI_PAGE" ]; then
          breaches_crit=$((breaches_crit + 1))
          breaches_page=0
          logger -t load-shedder "CRIT breach ''${breaches_crit}/$NEED: memPSI=''${MEM} cpuPSI=''${CPU}"
          snapshot "CRIT"
        elif [ "$MEM_I" -ge "$MEM_PSI_PAGE" ]; then
          breaches_page=$((breaches_page + 1))
          breaches_crit=0
          logger -t load-shedder "PAGE breach ''${breaches_page}/$NEED: memPSI=''${MEM} (CRITICAL level)"
          snapshot "PAGE"
        else
          # Pressure subsided — reset + notify recovery if we had shed
          if [ "$shed_level" -gt 0 ]; then
            logger -t load-shedder "RECOVERY: memPSI=''${MEM} — pressure resolved (shed_level was $shed_level)"
            # ── Recovery-after-clear: SINGLE-SHOT docker restart ──────────
            # AUTHORIZED DEVIATION from the fleet no-autorestart doctrine.
            # This is not a restart policy and not a supervisor: it is this
            # state machine COMPLETING its own transition. A full shed stops
            # docker; without this the box stays amputated until a human runs
            # one command. oci-analytics (the only public edge) died twice in
            # 24h that way: 2026-09-05 stop 19:50 → ~70min down, and
            # 2026-09-06 stop 05:34 after a FOUR-MINUTE pressure event that
            # had cleared by 05:36 (memPSI=0.02) → SEVEN HOURS down. Both
            # recoveries were literally `systemctl start docker.service`.
            # Rules that keep this honest:
            #   • fires ONLY here, on the demonstrated pressure-cleared edge
            #   • ONE attempt per episode — `recovery_failed` latches it off
            #     until docker is seen active again (see RE-ARMED), so a
            #     broken docker escalates to PAGE instead of flapping. We
            #     latch rather than exit because the unit is Restart=always;
            #     exiting would recreate the very retry loop this forbids.
            #   • LOUD either way — started or failed, ntfy hears about it
            if systemctl is-active --quiet docker.service; then
              # shed_level=1 (non-tier1 only) — docker never stopped, so the
              # thing to undo is the container shed, not the daemon. This
              # branch used to only send a notification saying a ship was
              # needed, which is how forty containers stayed down on an idle
              # box for hours. Same single-shot doctrine as the docker
              # recovery below: one attempt, latched off on failure, loud
              # either way.
              #
              # `docker start`, deliberately not container-init containers-up:
              # the containers still exist, so this needs no image pull and no
              # --force-recreate, and re-running a full bring-up is exactly
              # the load that caused the shed. The cost is that a shed
              # spanning a deploy leaves stale containers until the next ship.
              _shed_list=/run/load-shedder.shed-list
              if [ ! -s "$_shed_list" ]; then
                ntfy_send 2 "info" "Memory pressure RESOLVED" "memPSI now ''${MEM}% (was shed_level=$shed_level). docker up; nothing recorded as shed."
              elif [ "''${unshed_failed:-0}" -ne 0 ]; then
                logger -p daemon.err -t load-shedder "UNSHED: already attempted and failed — not retrying (manual action required)"
              else
                # "--" filtered here too: a list written by the pre-fix
                # shedder (see shed_non_tier1) lives until reboot, and one
                # "--" makes every later un-shed report FAILED.
                # shellcheck disable=SC2046
                _want=$(grep -vxF -e '--' "$_shed_list" | sort -u | tr '\n' ' ')
                # shellcheck disable=SC2086
                split_gone $_want
                _want="''${_present# }"; _gone="''${_gone# }"
                [ -n "$_gone" ] && logger -p daemon.warn -t load-shedder "UNSHED: dropped from the shed list, no such container (removed or renamed since the shed): $_gone"
                logger -t load-shedder "UNSHED: single-shot start of shed containers: $_want"
                # Core first, then dependency waves in bounded parallel
                # batches; each start's verdict is what the container did
                # (healthy/running), not whether `docker ps` listed it.
                _failf=/run/load-shedder.unshed-failed.$$; : > "$_failf"
                # shellcheck disable=SC2086
                start_in_waves $_want
                _first_fail=$(sort -u "$_failf" | tr '\n' ' ')
                _retried=""
                if [ -n "$_first_fail" ]; then
                  # ONE retry of what failed (the grist case: it exited because
                  # its SSO dependency was not up yet). Waves are rebuilt for
                  # the failed set, so its own dependencies still go first.
                  _retried="$_first_fail"
                  logger -t load-shedder "UNSHED: retrying once after the waves: $_first_fail"
                  : > "$_failf"
                  sleep "$UNSHED_DELAY"
                  # shellcheck disable=SC2086
                  start_in_waves $_first_fail
                fi
                _still=$(sort -u "$_failf" | tr '\n' ' ')
                rm -f "$_failf" 2>/dev/null || true
                _n_want=$(printf '%s\n' $_want | grep -c .)
                _n_up=$(docker ps --format '{{.Names}}' 2>/dev/null | grep -c . || true)
                if [ -z "$_still" ]; then
                  rm -f "$_shed_list" /run/load-shedder.fired 2>/dev/null || true
                  logger -t load-shedder "UNSHED: all shed containers restarted"
                  ntfy_send 2 "info" "RECOVERY — shed containers restarted" "memPSI cleared to ''${MEM}% (was shed_level=$shed_level). Single-shot restart of the shed list SUCCEEDED: $_n_want shed containers back, $_n_up running now. Retried after the waves: ''${_retried:-none}.''${_gone:+ Dropped, no such container: $_gone.}"
                else
                  unshed_failed=1
                  # Keep only what is still down: a name left here is started
                  # again by every later episode, even if stopped on purpose.
                  # shellcheck disable=SC2086
                  printf '%s\n' $_still > "$_shed_list"
                  logger -p daemon.err -t load-shedder "UNSHED FAILED: still down: $_still— NOT retrying"
                  ntfy_send 5 "page" "UNSHED FAILED — containers still down" "memPSI cleared to ''${MEM}% but these did not restart (after one retry): $_still. $_n_up containers running now. NOT retrying. Ship the VM or start them by hand.''${_gone:+ Dropped, no such container: $_gone.}"
                fi
              fi
            elif [ "''${recovery_failed:-0}" -ne 0 ]; then
              logger -p daemon.err -t load-shedder "RECOVERY: docker still down but restart already attempted and failed — not retrying (manual action required)"
            else
              logger -t load-shedder "RECOVERY: single-shot start of docker.service"
              timeout 120 systemctl start docker.service 2>/dev/null || true
              # Wait, don't sample once: docker.service is Restart=always, so a
              # first start that exits 1 is retried by systemd 5s later. On
              # 2026-09-30 a one-shot check 5s after the start read that retry
              # as failure and latched, while docker came up 15s later.
              _waited=0
              until systemctl is-active --quiet docker.service || [ "$_waited" -ge "$DOCKER_START_GRACE" ]; do
                sleep 5; _waited=$((_waited + 5))
              done
              if systemctl is-active --quiet docker.service; then
                rm -f /run/load-shedder.fired 2>/dev/null || true
                logger -t load-shedder "RECOVERY: docker.service started (live-restore reattaches containers)"
                start_missing_core
                ntfy_send 2 "info" "RECOVERY — docker restarted" "memPSI cleared to ''${MEM}% (was shed_level=$shed_level). Single-shot auto-start of docker.service SUCCEEDED. Verify containers, then ship if any are missing."
              else
                recovery_failed=1
                logger -p daemon.err -t load-shedder "RECOVERY FAILED: docker.service did not start — NOT retrying; manual intervention required"
                _cause=$(journalctl -u docker.service -n 60 -o cat --no-pager 2>/dev/null | grep -iE 'failed|level=(error|fatal)' | tail -n 2 | cut -c1-200 | tr '\n' ' ')
                ntfy_send 5 "page" "RECOVERY FAILED — docker did NOT start" "memPSI cleared to ''${MEM}% but the single-shot start of docker.service FAILED. NOT retrying. Cause: ''${_cause:-unknown}. Manual action required: systemctl status docker.service."
              fi
            fi
            shed_level=0
            nothing_alerted=0
          fi
          breaches_crit=0; breaches_page=0
        fi

        # ── Shed: one container at a time, never docker itself ────────────
        # Re-entered on every further NEED breaches, so pressure that comes back
        # takes the next container.
        if [ "$breaches_page" -ge "$NEED" ] || [ "$breaches_crit" -ge "$NEED" ]; then
          if [ "$breaches_page" -ge "$NEED" ]; then
            _lvl=2; _tag=SHED-PAGE; _sev=page; _pr=5; _limit=$MEM_PSI_PAGE
          else
            _lvl=1; _tag=SHED-CRIT; _sev=crit; _pr=4; _limit=$MEM_PSI_CRIT
          fi
          logger -t load-shedder "$_tag: memPSI=''${MEM} — shedding one container at a time"
          # New episode, new single shot: a failed UNSHED from an earlier
          # episode must not leave this one's containers down for good.
          [ "$shed_level" -eq 0 ] && unshed_failed=0
          if shed_non_tier1; then
            ntfy_send "$_pr" "$_sev" "LOAD SHED — containers stopped" "memPSI=''${MEM}% ≥ $_limit% × $NEED. Stopped one at a time:$SHED_STOPPED. Docker and tier1 [${tier1List}] keep running; the stopped ones are restarted once pressure clears."
            : > /run/load-shedder.fired 2>/dev/null || true
            nothing_alerted=0
            [ "$shed_level" -lt "$_lvl" ] && shed_level=$_lvl
          else
            [ "$shed_level" -eq 0 ] && shed_level=1
            if [ "$nothing_alerted" -eq 0 ]; then
              nothing_alerted=1
              logger -p daemon.err -t load-shedder "SHED-NONE: memPSI=''${MEM} and nothing left to shed"
              ntfy_send 5 "page" "MEMORY PRESSURE — nothing left to shed" "memPSI=''${MEM}% ≥ $_limit%. No sheddable container is running (tier1 [${tier1List}] is never stopped, docker is not stopped)."
            fi
          fi
          breaches_crit=0; breaches_page=0; sleep "$BACKOFF"
        fi

        sleep "$INTERVAL"
      done
    '';
  };

  home.file.".local/share/system-protection/load-shedder-arm-check.sh" = {
    executable = true;
    source = ./load-shedder-arm-check.sh;
  };

  home.file.".local/share/system-protection/load-shedder.service".text = ''
    [Unit]
    Description=Load shedder — stop containers on memory pressure to keep WireGuard/SSH alive
    After=multi-user.target
    [Service]
    Type=simple
    ExecStart=/opt/scripts/load-shedder.sh
    # Protected like WG/SSH: never starved, OOM-immune, top CPU priority — so it
    # can always run + act precisely when the box is under pressure.
    Slice=connectivity.slice
    OOMScoreAdjust=-999
    MemoryMin=12M
    MemoryMax=32M
    CPUWeight=10000
    Nice=-20
    Restart=always
    RestartSec=3
    User=root
    [Install]
    WantedBy=multi-user.target
  '';

  home.activation.installLoadShedder = lib.hm.dag.entryAfter ["linkGeneration"] ''
    (
    trap 'echo "[load-shedder] FAILED at line $LINENO: $BASH_COMMAND" >&2' ERR
    SUDO=""
    for p in /usr/bin/sudo /run/wrappers/bin/sudo /usr/local/bin/sudo; do
      [ -x "$p" ] && SUDO="$p" && break
    done
    [ -z "$SUDO" ] && echo "[load-shedder] no sudo — skipping" && exit 0

    SRC="$HOME/.local/share/system-protection"
    $SUDO mkdir -p /opt/scripts
    $SUDO cp -f "$SRC/load-shedder.sh" /opt/scripts/load-shedder.sh
    $SUDO chmod +x /opt/scripts/load-shedder.sh
    $SUDO cp -f "$SRC/load-shedder.service" /etc/systemd/system/load-shedder.service
    # ACTIVATION MUST NEVER BLOCK (2026-07-08 exit-255 deploy hang): every
    # systemctl timeout-capped + step markers; restart uses --no-block (the
    # is-active verify below still proves it armed).
    echo "[load-shedder] step: daemon-reload"
    timeout 15 $SUDO systemctl daemon-reload || true
    echo "[load-shedder] step: enable+restart (no-block)"
    timeout 10 $SUDO systemctl enable load-shedder.service 2>/dev/null || true
    timeout 10 $SUDO systemctl restart --no-block load-shedder.service 2>/dev/null || true
    sleep 2

    # VERIFY it actually armed. A silently-unguarded VM is exactly how oci-mail
    # thrashed to 85%% memPSI with the shedder never firing (2026-07-03): the
    # old activation swallowed install/start failures into a bare echo nobody
    # sees, and never confirmed the service came up. The arm check retries a
    # slow systemctl instead of reading a timed-out query as "inactive" (the
    # 2026-10-01 false marker on oci-analytics), restarts once on a real
    # inactive/failed, then FAIL LOUD + drop a persistent marker the health
    # report surfaces.
    $SUDO rm -f /run/load-shedder.deploy-failed 2>/dev/null || true
    if $SUDO sh "$SRC/load-shedder-arm-check.sh" ${toString armCheckAttempts} ${toString armCheckTimeoutSecs} ${toString armCheckPauseSecs}; then
      echo "[load-shedder] ARMED ✓ (MEMORY-PSI-ONLY: mem>=${toString memPsiCrit}% sustained → stop containers one at a time, never docker)"
    else
      echo "[load-shedder] ✗✗✗ FAILED TO ARM — VM UNPROTECTED against memory thrash ✗✗✗" >&2
      $SUDO sh -c 'echo "load-shedder inactive after HM activation $(date -u +%FT%TZ)" > /run/load-shedder.deploy-failed' 2>/dev/null || true
      logger -p daemon.err -t load-shedder "DEPLOY FAILED — service inactive after activation; VM UNPROTECTED against memory thrash" 2>/dev/null || true
    fi
    ) || echo "[load-shedder] activation error (see above) — check 'systemctl status load-shedder'"
  '';
}
