#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/scripts/cloud-ship-disk-headroom.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# cloud-ship-disk-headroom.sh -- refuse to start a deploy on a VM that has no room for it.
#
# A ship pulls a fresh image for most services before it recreates a container. On
# oci-apps (144 GB root, 65 GB of volumes) the deploy of Ship 38998754151 ran / to 100%
# (61 MB free): 26 of 59 services failed with "No space left on device" and compose
# left google-workspace-mcp half-recreated. Failing halfway is the worst outcome, so the
# check runs BEFORE any container is touched:
#   free >= MIN_FREE_GB             -> proceed
#   free <  MIN_FREE_GB             -> `docker image prune -f` (dangling images only: untagged
#                                      AND unreferenced, never a tagged or in-use image),
#                                      then re-measure
#   still < MIN_FREE_GB             -> return 1: the caller aborts the ship, nothing touched
# If the VM cannot be measured (ssh down, odd output) the guard warns and lets the ship go
# on, exactly as before -- it must never turn a transport blip into a refused deploy.
#
# Usage:  ship_disk_headroom_guard <vm> [min_free_gb=5]
# Needs `log` / `log_error` (cloud-ship-lib.sh) and, optionally, $SSH_OPTS.
# Env:    SHIP_MIN_FREE_GB overrides the default; 0 disables the guard.

# The big per-VM floor protects a FULL ship; a scoped ship of a few services needs a few hundred MB
# and must not be refused by it. $1 = services about to ship, $2 = the VM's declared floor (may be empty),
# $3 = RUNNER_ENVIRONMENT of the leg ("github-hosted" or "self-hosted"; #2178).
# Echoes the floor to apply: the VM floor from SHIP_FULL_MIN_SERVICES (default 8) services up, else 5.
# The VM floor (12 GB on oci-apps) is only for the self-hosted oci-apps-ship leg: a GitHub-hosted leg gets 5.
ship_effective_floor() {
  local n="${1:-0}" vmfloor="${2:-}" full="${SHIP_FULL_MIN_SERVICES:-8}" runner="${3:-}"
  [ "$runner" = "github-hosted" ] && { echo 5; return 0; }
  case "$n" in ''|*[!0-9]*) n=0 ;; esac
  case "$full" in ''|*[!0-9]*) full=8 ;; esac
  case "$vmfloor" in ''|*[!0-9]*) vmfloor=5 ;; esac
  if [ "$n" -ge "$full" ]; then echo "$vmfloor"; else echo 5; fi
}

_ship_free_gb() { # $1 = vm  -> integer GB free on / of that VM, or empty
  # shellcheck disable=SC2086
  ssh ${SSH_OPTS:-} -o BatchMode=yes -o ConnectTimeout=20 "$1" \
    "df -Pk / | awk 'NR==2{printf \"%d\", \$4/1048576}'" 2>/dev/null
}

ship_disk_headroom_guard() {
  local vm="$1" min="${2:-${SHIP_MIN_FREE_GB:-5}}" free
  case "$min" in ''|*[!0-9]*) min=5 ;; esac
  [ "$min" -eq 0 ] && { log "disk headroom guard disabled (SHIP_MIN_FREE_GB=0)"; return 0; }
  free="$(_ship_free_gb "$vm")"
  case "$free" in
    ''|*[!0-9]*) log "WARN: could not read free disk on $vm; headroom guard skipped"; return 0 ;;
  esac
  if [ "$free" -ge "$min" ]; then
    log "disk headroom: $vm has ${free} GB free (>= ${min} GB)"
    return 0
  fi
  log "disk headroom: $vm has ${free} GB free (< ${min} GB) -- pruning dangling images"
  # shellcheck disable=SC2086
  ssh ${SSH_OPTS:-} -o BatchMode=yes -o ConnectTimeout=20 "$vm" "docker image prune -f" >/dev/null 2>&1 || true
  free="$(_ship_free_gb "$vm")"
  case "$free" in ''|*[!0-9]*) log "WARN: could not re-read free disk on $vm after the prune; continuing"; return 0 ;; esac
  if [ "$free" -ge "$min" ]; then
    log "disk headroom: $vm has ${free} GB free after the prune (>= ${min} GB)"
    return 0
  fi
  # #2178: the fleet keeps no image history (owner order 2026-12-18). Before refusing, run the VM's declared image-gc
  # (/opt/scripts/image-gc.sh: removes every image no RUNNING container uses, keeps the declared on-demand and job images,
  # never touches a volume), then give concurrent builds on the same VM a bounded time to release their transient space.
  # The floor itself is never lowered.
  log "disk headroom: $vm still has ${free} GB free (< ${min} GB) -- running the declared image-gc"
  # shellcheck disable=SC2086
  ssh ${SSH_OPTS:-} -o BatchMode=yes -o ConnectTimeout=20 "$vm" "sudo -n /opt/scripts/image-gc.sh" >/dev/null 2>&1 || true
  local waited=0 wait_s="${SHIP_DISK_WAIT_S:-240}" step="${SHIP_DISK_WAIT_STEP_S:-30}"
  case "$wait_s" in ''|*[!0-9]*) wait_s=240 ;; esac
  case "$step" in ''|*[!0-9]*|0) step=30 ;; esac
  while :; do
    free="$(_ship_free_gb "$vm")"
    case "$free" in ''|*[!0-9]*) log "WARN: could not re-read free disk on $vm after the image-gc; continuing"; return 0 ;; esac
    if [ "$free" -ge "$min" ]; then
      log "disk headroom: $vm has ${free} GB free after the image-gc (>= ${min} GB)"
      return 0
    fi
    [ "$waited" -ge "$wait_s" ] && break
    log "disk headroom: $vm has ${free} GB free (< ${min} GB); waiting ${step}s for concurrent builds to release space (${waited}/${wait_s}s)"
    sleep "$step"; waited=$((waited + step))
  done
  log_error "disk headroom: $vm has only ${free} GB free after the prune (< ${min} GB). Refusing to deploy before touching any container -- free space on $vm (see the disk-janitor / volumes) or grow its root, then re-run. Override with SHIP_MIN_FREE_GB."
  return 1
}

# ── Read-only disk report (#2096 P3), logged next to the headroom line ──────────────────────
# What fills the VM, measured on every ship instead of guessed: root usage, `docker system df`,
# the 15 largest volumes, journal and /var/log sizes. READ ONLY: the remote script only lists
# and sums (the tester fails on any rm/prune/rmi/vacuum/truncate in it), and a failed or slow
# report never touches the ship (warn and go on, like an unreadable headroom).
SHIP_DISK_REPORT_REMOTE='
set -u
echo "root: $(df -Ph / | awk "NR==2{print \$3\" used, \"\$4\" free (\"\$5\")\"}")"
timeout 30 docker system df 2>/dev/null | sed "s/^/docker: /"
timeout 30 docker system df -v 2>/dev/null | awk "/^VOLUME NAME/{f=1;next} /^\$/{if(f)exit} f{print \$NF\" \"\$1}" | sort -h -r | head -15 | sed "s/^/volume: /"
echo "journal: $(journalctl --disk-usage 2>/dev/null | grep -oE "[0-9]+(\\.[0-9]+)?[KMGT]?B?" | head -1)"
echo "var-log: $(du -sh /var/log 2>/dev/null | cut -f1)"
'

ship_disk_report() { # $1 = vm ; read-only, never fails the ship
  local vm="$1" out
  # shellcheck disable=SC2086
  out="$(timeout "${SHIP_DISK_REPORT_TIMEOUT_S:-90}" ssh ${SSH_OPTS:-} -o BatchMode=yes -o ConnectTimeout=20 "$vm" "bash -s" <<< "$SHIP_DISK_REPORT_REMOTE" 2>/dev/null)" || {
    log "WARN: disk report on $vm unavailable (ssh/timeout); the ship goes on"; return 0; }
  log "disk report $vm:"
  while IFS= read -r _l; do log "    $_l"; done <<< "$out"
  return 0
}

# ── Clean up after the deploy: drop the images this ship REPLACED ───────────────────────────
# `docker image prune -f` only removes untagged layers. A redeploy leaves the previous
# version of every service's image TAGGED (the tag moved, the old image id stayed around
# with a different tag or digest), and on oci-apps that was ~8 GB per full ship.
#
# Scope is deliberately narrow: only repositories that a container on the VM runs RIGHT NOW
# (i.e. services this ship just deployed), and only image ids that NO container -- running or
# stopped -- references. `docker rmi` is never forced, so an image that is somehow still in use
# is refused by docker itself. Images of repositories nothing runs (rollback copies of services
# that were never redeployed) are not touched.
#
# The remote script is a single here-doc so the test can run it against a stub `docker`.
SHIP_PRUNE_REPLACED_REMOTE='
set -u
used="$(docker ps -aq | xargs -r docker inspect --format "{{.Image}}" 2>/dev/null | sort -u)"
repos="$(docker ps -a --format "{{.Image}}" | sed -E "s/@sha256:.*//; s/:[^/]*\$//" | sort -u)"
removed=0
for repo in $repos; do
  docker image ls --no-trunc --filter "reference=$repo" --format "{{.Repository}}:{{.Tag}} {{.ID}}" 2>/dev/null | while read -r ref id; do
    case "$ref" in *"<none>"*) continue ;; esac
    printf "%s\n" "$used" | grep -qxF "$id" && continue
    if docker rmi "$ref" >/dev/null 2>&1; then echo "removed $ref"; fi
  done
done
'

ship_prune_replaced_images() { # $1 = vm
  local vm="$1" out
  # shellcheck disable=SC2086
  out="$(ssh ${SSH_OPTS:-} -o BatchMode=yes -o ConnectTimeout=20 "$vm" "bash -s" <<< "$SHIP_PRUNE_REPLACED_REMOTE" 2>/dev/null)" || {
    log "WARN: could not prune replaced images on $vm (ssh); disk is left for the disk-janitor"; return 0; }
  log "prune replaced images on $vm: $(printf '%s\n' "$out" | grep -c '^removed ') image tag(s) removed"
  [ -z "$out" ] || printf '%s\n' "$out" | sed 's/^/    /'
  return 0
}

# ── #2249 runner-host disk: a self-hosted leg pulls, extracts and builds on the runner HOST (oci-apps), whatever VM it
# deploys to. Every such job records how far it took / down (free before, lowest while running, after). Until
# SHIP_BURST_SAMPLES jobs are recorded a short disk only warns; from then on a job starts only while
# free >= runtime reserve + largest recorded burst + SHIP_BURST_MARGIN_GB (bounded wait, then it fails loudly). An unreadable disk
# or record fails once enforcing. GitHub-hosted legs are not touched.
_ship_free_mib() { df -Pm / 2>/dev/null | awk 'NR==2{printf "%d", $4}'; }
_ship_total_mib() { df -Pm / 2>/dev/null | awk 'NR==2{printf "%d", $2}'; }
# #2249 owner rule: per VM the containers use at most (disk - OS) x 95%, so the runtime reserve that must stay free,
# even in the middle of a deploy, is 5% of (disk - OS), rounded UP, in MiB. $1 = declared OS reserve in GiB; empty or
# not a number = 5% of the whole disk (stricter). Echoes nothing when the disk is unreadable.
# This is NOT the per-VM min_free_gb: that one is the space a FULL ship needs (ship_disk_headroom_guard), never a
# runtime reserve; using it here counted a full ship on top of every leg's measured burst and refused every deploy.
ship_runtime_reserve_mib() {
  local total os="${1:-}" base
  total="$(_ship_total_mib)"
  case "$total" in ''|*[!0-9]*) return 0 ;; esac
  case "$os" in ''|*[!0-9]*) os=0 ;; esac
  base=$((total - os * 1024)); [ "$base" -gt 0 ] || base="$total"
  echo $(( (base * 5 + 99) / 100 ))
}
# the record outlives the ephemeral runners: a docker volume on the host, reached with an image every ship runner already has
_ship_burst_store() { # cat | add <line> | begin <id> | end <id> | active (count of legs running now)
  docker run --rm -v ship-disk-burst:/s --entrypoint sh "${SHIP_BURST_IMAGE:-ghcr.io/diegonmarcos/gha-runner-ship:latest}" \
    -c 'mkdir -p /s/active; touch /s/bursts
        case "$1" in
          add) printf "%s\n" "$2" >> /s/bursts ;;
          begin) : > "/s/active/$2" ;;
          end) rm -f "/s/active/$2" ;;
          active) find /s/active -type f -mmin -100 | wc -l ;;
          *) cat /s/bursts ;;
        esac' _ "$@"
}
# other ship legs on this host right now (a marker older than 100 min is a killed job: the job timeout is 90)
_ship_other_legs() {
  local m c
  m="$(_ship_burst_store active 2>/dev/null)"; c="$(docker ps -q --filter name=cloud-builder-ship- 2>/dev/null | grep -c .)"
  case "$m" in ''|*[!0-9]*) m=1 ;; esac   # unreadable: assume someone is there and wait
  echo $((m + c))
}

# The threshold is computed in MiB, never rounded: runtime reserve + largest recorded burst + margin. The largest only goes up,
# unless SHIP_BURST_SAMPLES oci-apps Ship legs have been recorded since the leg split (era=split): then the records since
# the split decide. home-manager import records (kind=import) raise the maximum but do not count towards the samples.
# Usage: ship_runner_preflight <os_reserve_gb>   (the reserve is ship_runtime_reserve_mib of it)
ship_runner_preflight() {
  [ "${RUNNER_ENVIRONMENT:-}" = "self-hosted" ] || return 0
  local reserve assumed="${SHIP_BURST_GB:-4}" min_n="${SHIP_BURST_SAMPLES:-10}" margin="${SHIP_BURST_MARGIN_GB:-1}"
  local rec n max need free waited=0 wait_s="${SHIP_DISK_WAIT_S:-600}" step="${SHIP_DISK_WAIT_STEP_S:-30}"
  reserve="$(ship_runtime_reserve_mib "${1:-}")"
  # the burst recorder checks the lowest point of this leg against the same reserve
  SHIP_RESERVE_MIB="$reserve"
  rec="$(_ship_burst_store cat)" || { echo "::error::runner disk preflight: burst record unreadable"; return 1; }
  read -r n max <<< "$(printf '%s\n' "$rec" | awk -v k="$min_n" '
    $1 ~ /^[0-9]+$/ { v = $1 + 0; if (!/ kind=import/) n++; if (v > m) m = v
      if (/ era=split/) { if (v > sm) sm = v; if (/ vm=oci-apps / && !/ kind=import/) s++ } }
    END { if (s >= k) m = sm; printf "%d %d", n, m }')"
  if [ "$n" -lt "$min_n" ]; then
    [ "$max" -ge $((assumed * 1024)) ] || max=$((assumed * 1024))
    free="$(_ship_free_mib)"
    case "$free$reserve" in ''|*[!0-9]*) echo "::warning::runner disk preflight: disk unreadable (warn-only, $n/$min_n jobs measured)"; return 0 ;; esac
    need=$((reserve + max + margin * 1024))
    if [ "$free" -ge "$need" ]; then echo "runner disk preflight: ${free} MiB free, needs ${need} MiB ($n/$min_n jobs measured, warn-only)"
    else echo "::warning::runner disk preflight: ${free} MiB free < ${need} MiB (reserve ${reserve} MiB + burst ${max} MiB + ${margin} GiB); warn-only, $n/$min_n jobs measured"; fi
    return 0
  fi
  case "$reserve" in ''|*[!0-9]*) echo "::error::runner disk preflight: disk size unreadable, no runtime reserve"; return 1 ;; esac
  need=$((reserve + max + margin * 1024))
  while :; do
    free="$(_ship_free_mib)"
    case "$free" in ''|*[!0-9]*) echo "::error::runner disk preflight: free space unreadable"; return 1 ;; esac
    if [ "$free" -ge "$need" ]; then
      echo "runner disk preflight: ${free} MiB free, needs ${need} MiB (reserve ${reserve} MiB + measured burst ${max} MiB + ${margin} GiB, $n jobs)"; return 0
    fi
    [ "$waited" -ge "$wait_s" ] && break
    # nobody else is shipping: nothing will be given back by waiting
    [ "$(_ship_other_legs)" -gt 0 ] || break
    echo "runner disk preflight: ${free} MiB free < ${need} MiB, another ship leg is running; waiting ${step}s (${waited}/${wait_s}s)"
    sleep "$step"; waited=$((waited + step))
  done
  echo "::error::runner disk preflight: ${free} MiB free, a ship needs ${need} MiB (reserve ${reserve} MiB + measured burst ${max} MiB + ${margin} GiB). Nothing was pulled. Free space on the runner host, or rerun this leg GitHub-hosted by hand (config.json native.ship_hosted_fallback)."
  return 1
}

# Usage: ship_burst_start; trap ship_burst_stop EXIT
ship_burst_start() {
  [ "${RUNNER_ENVIRONMENT:-}" = "self-hosted" ] || return 0
  SHIP_BURST_ID="${GITHUB_RUN_ID:-0}-${GITHUB_JOB:-job}-${SSH_ALIAS:-vm}"
  _ship_burst_store begin "$SHIP_BURST_ID" || echo "::warning::runner disk: could not mark this leg as running"
  SHIP_BURST_BEFORE="$(_ship_free_mib)"
  SHIP_BURST_LOWFILE="$(mktemp)"
  echo "$SHIP_BURST_BEFORE" > "$SHIP_BURST_LOWFILE"
  ( low="$SHIP_BURST_BEFORE"
    while sleep "${SHIP_BURST_EVERY_S:-5}"; do
      f="$(_ship_free_mib)"
      case "$f" in ''|*[!0-9]*) continue ;; esac
      [ "$f" -ge "$low" ] || { low="$f"; echo "$low" > "$SHIP_BURST_LOWFILE"; }
    done ) >/dev/null 2>&1 &
  SHIP_BURST_PID=$!
}

# A job whose start and stop are separate steps hands the sampler over (the background process outlives its step)
ship_burst_export() {
  [ -n "${SHIP_BURST_PID:-}" ] || return 0
  printf 'SHIP_BURST_PID=%s\nSHIP_BURST_BEFORE=%s\nSHIP_BURST_LOWFILE=%s\nSHIP_BURST_ID=%s\nSHIP_RESERVE_MIB=%s\n' "$SHIP_BURST_PID" "$SHIP_BURST_BEFORE" "$SHIP_BURST_LOWFILE" "$SHIP_BURST_ID" "${SHIP_RESERVE_MIB:-}" >> "$GITHUB_ENV"
}

ship_burst_stop() {
  [ -n "${SHIP_BURST_PID:-}" ] || return 0
  local before="$SHIP_BURST_BEFORE" after low burst
  kill "$SHIP_BURST_PID" 2>/dev/null || true
  SHIP_BURST_PID=""
  _ship_burst_store end "${SHIP_BURST_ID:-none}" || true
  after="$(_ship_free_mib)"; low="$(cat "$SHIP_BURST_LOWFILE" 2>/dev/null)"; rm -f "$SHIP_BURST_LOWFILE"
  case "$before$after$low" in ''|*[!0-9]*) echo "::warning::runner disk burst not recorded (unreadable disk)"; return 0 ;; esac
  [ "$after" -ge "$low" ] || low="$after"
  burst=$((before - low)); [ "$burst" -gt 0 ] || burst=0
  echo "::notice::runner disk burst ${burst} MiB (free before ${before}, lowest ${low}, after ${after} MiB)"
  # the owner rule holds in the middle of a deploy too: going under the runtime reserve is an error, recorded with the burst
  local breach=""
  case "${SHIP_RESERVE_MIB:-}" in ''|*[!0-9]*) ;; *)
    if [ "$low" -lt "$SHIP_RESERVE_MIB" ]; then
      breach=" breach=1"
      echo "::error::runner disk: free went down to ${low} MiB during this leg, under the runtime reserve ${SHIP_RESERVE_MIB} MiB (5% of disk - OS)"
    fi ;; esac
  _ship_burst_store add "$burst before=$before low=$low after=$after run=${GITHUB_RUN_ID:-} vm=${SSH_ALIAS:-} kind=${SHIP_BURST_KIND:-ship} era=split${breach}" \
    || echo "::warning::runner disk burst not recorded (store unreachable)"
  return 0
}
