#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/scripts/cloud-ship-ci-builder-dispatch.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# ╔══════════════════════════════════════════════════════════════════╗
# ║ CI/CD dispatch — routes to container or HM engine                ║
# ║                                                                  ║
# ║ Usage: dispatch.sh {ship|ship-hm} <vm-alias> [service-filter]   ║
# ╚══════════════════════════════════════════════════════════════════╝
set -u

# NOTE: bash's ${var:?msg} parser terminates the message at the FIRST `}`.
# Embedding `{ship|ship-hm}` inside the message causes premature termination,
# leaving CMD with the trailing literal " <vm>}" appended (and the ship-hm
# routing below silently never matches). Use an explicit guard instead.
if [ "$#" -lt 1 ]; then
    echo "Usage: dispatch.sh ship-or-ship-hm vm-alias [service-filter]" >&2
    exit 1
fi
CMD="$1"
shift

# ── Route ship-hm to HM engine ──
if [ "$CMD" = "ship-hm" ]; then
    REPO_ROOT="${GITHUB_WORKSPACE:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
    exec bash "$REPO_ROOT/.github/workflows/scripts/cloud-ship-orchestrate-homemanager.sh" "$@"
fi

# ── Container ship engine (existing logic) ──
VM="${1:?Usage: dispatch.sh ship <vm> [service-filter]}"
FILTER="${2:-}"
REPO_ROOT="${GITHUB_WORKSPACE:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
cd "$REPO_ROOT"

# ── Source shared lib (log, log_error, helpers) ──
# Must happen before first `log` call below. Lib lives next to this script
# in dist/scripts/ (deployed via build.sh).
_DISPATCH_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=cloud-ship-lib.sh
. "$_DISPATCH_DIR/cloud-ship-lib.sh"

# ── Trace collection ─────────────────────────────────────────────
RUN_START=$(date +%s)
TRACE_SERVICES="[]"

# 2026-04-27 migrated: cloud-data-gha-config.json -> build-gha.json
# We accept either the canonical build-gha.json (preferred) or materialise
# the _gha slice from consolidated into a tmpfile (with wg_ip joined from
# .vms[].ssh_alias) so downstream jq filters operating on .vms[VM].
# {wg_ip,host,user,ssh_secret} keep working.
GHA_CONFIG=""
for _p in \
    "/app/build-gha.json" \
    "${CLOUD_ROOT:-$REPO_ROOT}/1_cloud-configs/dist/build-gha.json" \
    "${CLOUD_ROOT:-$REPO_ROOT}/cloud-data/build-gha.json" \
    "${CLOUD_ROOT:-$REPO_ROOT}/build-gha.json"; do
    [ -f "$_p" ] && { GHA_CONFIG="$_p"; break; }
done
if [ -z "$GHA_CONFIG" ]; then
    # Fallback: extract _gha slice from consolidated.
    _CONS_FOR_GHA=""
    for _p in \
        "/app/_cloud-data-consolidated.json" \
        "${CLOUD_ROOT:-$REPO_ROOT}/1_cloud-configs/dist/_cloud-data-consolidated.json" \
        "${CLOUD_ROOT:-$REPO_ROOT}/cloud-data/_cloud-data-consolidated.json" \
        "${CLOUD_ROOT:-$REPO_ROOT}/_cloud-data-consolidated.json"; do
        [ -f "$_p" ] && { _CONS_FOR_GHA="$_p"; break; }
    done
    if [ -n "$_CONS_FOR_GHA" ]; then
        GHA_CONFIG="${RUNNER_TEMP:-/tmp}/gha-config.json"
        jq '
          ._gha as $g
          | (.vms | to_entries | map({key: .value.ssh_alias, value: .value.wg_ip}) | from_entries) as $alias_to_wg
          | $g
          | .vms |= with_entries(.value += {wg_ip: ($alias_to_wg[.key] // null)})
        ' "$_CONS_FOR_GHA" > "$GHA_CONFIG"
    else
        for _p in \
            "/app/cloud-data-gha-config.json" \
            "${CLOUD_ROOT:-$REPO_ROOT}/1_cicd/dist/cloud-data-gha-config.json" \
            "${CLOUD_ROOT:-$REPO_ROOT}/1_cicd/dist/z_archive/cloud-data-gha-config.json" \
            "${CLOUD_ROOT:-$REPO_ROOT}/cloud-data/cloud-data-gha-config.json" \
            "${CLOUD_ROOT:-$REPO_ROOT}/cloud-data-gha-config.json"; do
            [ -f "$_p" ] && { GHA_CONFIG="$_p"; break; }
        done
    fi
fi
if [ -z "$GHA_CONFIG" ]; then
  echo "FATAL: build-gha.json (or legacy fallbacks) not found" >&2
  exit 1
fi

# Get services for this VM
SERVICES=$(jq -r --arg vm "$VM" '
  .services | to_entries[]
  | select(.value.vm == $vm)
  | [.value.dir, .key]
  | join("|")
' "$GHA_CONFIG")

if [ -z "$SERVICES" ]; then
  echo "No services found for VM: $VM"
  exit 0
fi

# CHANGED_DIRS: passed from GHA detect job, or empty = ship all (CLI/Dagu)
CHANGED_DIRS="${CHANGED_DIRS:-}"
[ -n "$CHANGED_DIRS" ] && echo "Changed dirs: $CHANGED_DIRS"

TOTAL=$(echo "$SERVICES" | wc -l)
_CORES=$(nproc 2>/dev/null || echo 2)
MAX_PARALLEL="${SHIP_PARALLEL:-$(( _CORES > 1 ? _CORES - 1 : 1 ))}"  # nproc-1, min 1

# ── Pre-establish SSH multiplex master connection ────────────────
# One persistent connection — all parallel services reuse it via ControlPath
SSH_OPTS="-o ConnectTimeout=20 -o ControlMaster=auto -o ControlPath=/tmp/ssh-mux-%r@%h:%p -o ControlPersist=300 -o ServerAliveInterval=15 -o ServerAliveCountMax=8"
timeout 90 ssh $SSH_OPTS -fNM "$VM" 2>/dev/null && log "SSH multiplex master established to $VM" || log "SSH multiplex: $VM unreachable (will retry per-service)"
# ponytail: auto re-establishes a fresh master if the pre-warmed one dies mid-ship (exit 255 cascade fix)
SSH_OPTS="-o ConnectTimeout=20 -o ControlMaster=auto -o ControlPath=/tmp/ssh-mux-%r@%h:%p -o ControlPersist=300 -o ServerAliveInterval=15 -o ServerAliveCountMax=8"

# ── Warm declared arch runners (for cross-arch docker builds) ────
# Services with docker.arch != HOST_ARCH need a remote builder (e.g. arm64
# → oci-apps cloud-builder-x). Source of truth: 9_others/build.json
# (.runners), materialised by 9_others/build.sh into dist/build-workflows.json.
# Export CLOUD_BUILDER_<ARCH>_READY=1 so step_docker skips its live probe.
RUNNERS_JSON=""
for _p in \
    "/app/build-workflows.json" \
    "${CLOUD_ROOT:-$REPO_ROOT}/1_cloud-configs/dist/build-workflows.json" \
    "${CLOUD_ROOT:-$REPO_ROOT}/9_others/src/build-workflows.json"; do
    [ -f "$_p" ] && { RUNNERS_JSON="$_p"; break; }
done
if [ -n "$RUNNERS_JSON" ]; then
    _HOST_ARCH=$(uname -m)
    case "$_HOST_ARCH" in
        x86_64)  _HOST_ARCH_DOCKER="amd64" ;;
        aarch64) _HOST_ARCH_DOCKER="arm64" ;;
        *)       _HOST_ARCH_DOCKER="$_HOST_ARCH" ;;
    esac
    # Collect distinct docker.arch values across matching services
    _ARCHES=$(while IFS='|' read -r dir _; do
        bj="$REPO_ROOT/a_solutions/$dir/build.json"
        [ -f "$bj" ] || continue
        jq -r '.docker.arch // empty' "$bj" 2>/dev/null
    done <<< "$SERVICES" | sort -u)
    for _arch in $_ARCHES; do
        [ "$_arch" = "$_HOST_ARCH_DOCKER" ] && continue
        _type=$(jq -r --arg a "$_arch" '.runners[$a].type // empty' "$RUNNERS_JSON")
        _host=$(jq -r --arg a "$_arch" '.runners[$a].host // empty' "$RUNNERS_JSON")
        [ "$_type" = "ssh" ] || continue
        [ -z "$_host" ] && continue
        if timeout 90 ssh -o ConnectTimeout=20 -o ControlMaster=auto -o ControlPath=/tmp/ssh-mux-%r@%h:%p -o ControlPersist=300 -o ServerAliveInterval=15 -o ServerAliveCountMax=8 -fNM "$_host" 2>/dev/null; then
            log "Runner for arch=$_arch warmed: $_host"
            export "CLOUD_BUILDER_$(echo "$_arch" | tr '[:lower:]' '[:upper:]')_READY=1"
        else
            log_error "Runner for arch=$_arch UNREACHABLE (host=$_host). ship for arm64 services will fail."
        fi
    done
fi

# ── Materialise a_solutions, then assert it (before parallel workers) ──
#
# a_solutions is a separate repository (cloud-u-containers) since 2026-09-06.
# When it was a submodule this block cloned it with a mounted deploy key; the
# reason a clone is STILL needed is that the cloud-builder git-clones
# cloud-infra itself and its entrypoint re-syncs that clone with a `git nuke`
# ending in `git clean -fdx`. a_solutions is untracked AND gitignored in
# cloud-infra now, so that clean reaches straight into this path.
#
# Bind-mounting the runner's checkout here was tried first and is NOT safe:
# the clean cannot unlink the mountpoint but happily deletes the files inside
# it, leaving a half-erased tree. That produced two different symptoms from
# the same cause — run 34031253391 reported a HOLLOW GREEN
# ("SKIP <svc> (no build.sh)" ... "0 ok, 0 failed, 52 skipped of 52") because
# the service dirs were gone, and run 34034637814 failed a nix build with
# "Path '_shared/engine.nix' does not exist in Git repository" because nix
# flakes only see git-tracked files and the tracked ones had been deleted.
#
# Cloning HERE — after the entrypoint has finished nuking — is deterministic:
# nothing runs afterwards to erase it, and it yields a clean, root-owned,
# fully-tracked git repo, which is what nix flake evaluation requires.
# cloud-u-containers is PUBLIC, so this needs no credential at all.
#
# A_SOLUTIONS_SHA pins the commit the ship workflow detected, so the tree that
# gets BUILT is the tree that was DIFFED. Unset (e.g. ship-hm, which mounts
# the whole workspace and already has a good tree) means: use what is here,
# and only clone if there is nothing.
_AS_DIR="$REPO_ROOT/a_solutions"
_as_svc_count() { find "$_AS_DIR" -mindepth 2 -maxdepth 2 -name build.sh 2>/dev/null | wc -l | tr -d ' '; }
_as_head() { git -C "$_AS_DIR" rev-parse HEAD 2>/dev/null || true; }

if [ "$(_as_svc_count)" -eq 0 ] \
   || { [ -n "${A_SOLUTIONS_SHA:-}" ] && [ "$(_as_head)" != "$A_SOLUTIONS_SHA" ]; }; then
  log "Materialising a_solutions from cloud-u-containers${A_SOLUTIONS_SHA:+ @ $A_SOLUTIONS_SHA} (have: $(_as_svc_count) build.sh, head: $(_as_head))"
  rm -rf "$_AS_DIR"
  if ! git clone --quiet https://github.com/diegonmarcos/cloudy-u-containers.git "$_AS_DIR" >&2; then
    log_error "a_solutions clone FAILED — cloud-u-containers unreachable over public HTTPS"
    exit 1
  fi
  if [ -n "${A_SOLUTIONS_SHA:-}" ] \
     && ! git -C "$_AS_DIR" checkout --quiet --detach "$A_SOLUTIONS_SHA" 2>/dev/null; then
    log_error "a_solutions: commit $A_SOLUTIONS_SHA not found after clone — refusing to build a different tree than the one detect diffed"
    exit 1
  fi
fi

# Assert. A hollow green — every service SKIPped as "(no build.sh)" while the
# run reports success — is the exact failure this exists to make impossible.
_as_n="$(_as_svc_count)"
if [ "$_as_n" -eq 0 ] || [ ! -f "$_AS_DIR/_shared/engine.nix" ]; then
  log_error "a_solutions is not usable at $_AS_DIR (${_as_n} service build.sh, _shared/engine.nix $([ -f "$_AS_DIR/_shared/engine.nix" ] && echo present || echo MISSING))"
  log_error "  Aborting before every service SKIPs as 'no build.sh' and the run reports a green that shipped nothing."
  exit 1
fi
log "a_solutions ready: ${_as_n} service build.sh @ $(git -C "$_AS_DIR" rev-parse --short HEAD 2>/dev/null || echo '?')"

# #1064: the sops-encrypted secrets are NOT in the public cloud-u-containers
# any more. They come from the private cloud-me-pvt-vault (Linux-Containers/),
# which every ship workflow already clones (fetch-vault, read-only deploy key)
# and mounts at $HOME/git/cloud-vault. Overlay them into the a_solutions tree
# at the same relative paths, so step_secrets and engine.nix read
# <svc>/src/secrets.yaml exactly as before. Fails closed: a missing or short
# vault must not ship services without their secrets. Idempotent.
_VAULT_ROOT="${VAULT_DIR:-$HOME/git/cloud-vault}"
OVERLAY_OPTIONAL=1 bash "$_DISPATCH_DIR/overlay-private-secrets.sh" "$_VAULT_ROOT" "$_AS_DIR" >&2 \
  || { log_error "private secrets overlay failed — refusing to ship without the vault's sops files"; exit 1; }

# build.ship_hold (string = reason): a registered service whose build cannot succeed
# yet (e.g. its upstream GHCR package is not readable) is held out of the ship, so
# one pending service does not fail the build gate and skip every other deploy.
# Runs AFTER a_solutions is materialised (build.json is not there before). Config, dist and routes stay; remove the field to ship it. (`enabled:false` is NOT
# a ship filter: disabled services such as postlite still build and deploy.)
if [ -n "$SERVICES" ]; then
  _held=""
  SERVICES=$(echo "$SERVICES" | while IFS='|' read -r _d _n; do
    _bj="$REPO_ROOT/a_solutions/$_d/build.json"
    _why=$(jq -r '.build.ship_hold // empty' "$_bj" 2>/dev/null || true)
    if [ -n "$_why" ]; then echo "HELD $_n: $_why" >&2; continue; fi
    echo "$_d|$_n"
  done)
fi


# ── Update cloud-data submodule ONCE (locked, before parallel workers) ──
# Per-service parallel updates race on .git/modules/cloud-data/config lock
# and each one prints every unstaged file — huge log spam + "File exists"
# lock errors. Run serially here; per-service nix step is gated by the
# CLOUD_DATA_PRESTAGED_BY_CI flag set below.
if [ -f "$REPO_ROOT/.gitmodules" ] && [ -d "$REPO_ROOT/1_cicd/dist" ]; then
  _CD_LOCK=/tmp/cloud-data-submodule.lock
  (
    flock -w 60 9 || { log_error "Could not acquire cloud-data submodule lock after 60s"; exit 1; }
    log "Updating 1_cicd/dist submodule (once, serialized for parallel ship jobs)"
    if ! git -C "$REPO_ROOT" -c submodule."1_cicd/dist".update=checkout \
         submodule update --remote --init --force 1_cicd/dist 2>&1 \
         | while IFS= read -r line; do log "  $line"; done; then
      log "WARN: 1_cicd/dist update failed — ship will use the pinned commit (may be stale)"
    fi
  ) 9>"$_CD_LOCK"
fi

# ── Pre-stage cloud-data into all services' src/ (before parallel jobs) ──
# Parallel builds race on git index — stage everything once, serially.
# Two passes: 1) resolve symlinks to real files, 2) copy for include_cloud_data
CLOUD_DATA_DIR="$REPO_ROOT/1_cicd/dist"
CLOUD_DATA_PRESTAGED=""
if [ -d "$CLOUD_DATA_DIR" ]; then
  echo "Pre-staging cloud-data: resolving symlinks + copying flagged services"

  # Pass 1: Resolve external *.json symlinks in ALL services' src/ to real files.
  # Nix flakes can't follow symlinks into submodules — must be real files.
  # Matches any symlink whose target is OUTSIDE the service directory
  # (covers cloud-data-*.json, _cloud-data-*.json, and build-{container}.json).
  # The `case` guard skips intra-service symlinks like build.json → ../build.json.
  while IFS='|' read -r dir name; do
    SRC="$REPO_ROOT/a_solutions/$dir/src"
    SVC_DIR="$REPO_ROOT/a_solutions/$dir"
    [ -d "$SRC" ] || continue
    for f in "$SRC"/*.json; do
      [ -L "$f" ] || continue
      REAL_TARGET=$(readlink -f "$f" 2>/dev/null || true)
      case "$REAL_TARGET" in
        "$SVC_DIR"/*) continue ;;  # intra-service — nix can follow
      esac
      if [ -f "$REAL_TARGET" ]; then
        rm "$f"
        cp "$REAL_TARGET" "$f"
        CLOUD_DATA_PRESTAGED="$CLOUD_DATA_PRESTAGED $f"
      elif [ ! -e "$f" ]; then
        # 2026-09-06: a DANGLING external symlink (build-<svc>.json pointing
        # at a 1_cloud-configs/dist file that no longer exists because the
        # service was renamed/removed) used to be left in place — and a
        # dangling link in the build context is fatal to `COPY` (BuildKit:
        # "failed to calculate checksum ... not found") and to nix. Drop it
        # from the staging tree; it cannot contribute anything. The source
        # repo still needs the link removed (say so), this only unblocks CI.
        echo "WARN: $dir/src/$(basename "$f") dangles -> $(readlink "$f") — removed from staging tree; delete it in cloud-u-containers" >&2
        rm -f "$f"
      fi
    done
  done <<< "$SERVICES"

  # Pass 2: Copy cloud-data for services with include_cloud_data=true
  while IFS='|' read -r dir name; do
    SVC_DIR="$REPO_ROOT/a_solutions/$dir"
    BUILD_JSON="$SVC_DIR/build.json"
    [ -f "$BUILD_JSON" ] || continue
    INCLUDE=$(node -e "try{const c=require('$BUILD_JSON');process.stdout.write(String(c.build?.include_cloud_data||''))}catch{}" 2>/dev/null)
    [ "$INCLUDE" = "true" ] || continue
    SRC="$SVC_DIR/src"
    [ -d "$SRC" ] || continue
    for f in "$CLOUD_DATA_DIR"/*.json; do
      [ -f "$f" ] || continue
      BASENAME=$(basename "$f")
      TARGET="$SRC/$BASENAME"
      [ -f "$TARGET" ] && continue  # already resolved in pass 1
      cp "$f" "$TARGET"
      CLOUD_DATA_PRESTAGED="$CLOUD_DATA_PRESTAGED $TARGET"
    done
  done <<< "$SERVICES"

  # Single git add for all resolved/copied files — no index race
  if [ -n "$CLOUD_DATA_PRESTAGED" ]; then
    RELS=""
    for t in $CLOUD_DATA_PRESTAGED; do
      RELS="$RELS $(realpath --relative-to="$REPO_ROOT" "$t")"
    done
    git -C "$REPO_ROOT" add $RELS
    echo "Staged $(echo $CLOUD_DATA_PRESTAGED | wc -w) cloud-data files across services"
  fi
  export CLOUD_DATA_PRESTAGED_BY_CI=true
fi

echo "═══════════════════════════════════════════════"
echo "Ship → $VM ($TOTAL services, max $MAX_PARALLEL parallel)"
echo "═══════════════════════════════════════════════"

# ── Ship-phase verb (PLAN-ghcr-artifacts.md item 2) ───────────────
# SHIP_MODE selects which per-service build.sh verb ship_one() invokes:
#   unset / "ship" (default) -> ship        (build+push+deploy, TODAY's
#                                             single-job behaviour, unchanged)
#   "build"                  -> ship-build  (build+push images only, no VM
#                                             touched at all — the split
#                                             ship.yml `build` job)
#   "deploy"                 -> redeploy    (render configs/secrets + rsync +
#                                             compose pull/up + health, NO
#                                             image rebuild — the split
#                                             ship.yml `deploy` job; needs:
#                                             build guarantees the image this
#                                             pulls was just pushed)
# Digest-pinning the deploy pull (DEPLOY_IMAGE_DIGEST, consumed by
# rewrite_compose_image_refs in the engine) is NOT wired through here yet —
# deferred follow-up, same as item 4's "land with no runner_label first"
# staging. `redeploy` still correctly deploys the image `ship-build` just
# pushed as :latest, ordered by the job-level `needs: build`.
case "${SHIP_MODE:-ship}" in
  build)  SHIP_VERB="ship-build" ;;
  deploy) SHIP_VERB="redeploy" ;;
  *)      SHIP_VERB="ship" ;;
esac
echo "SHIP_MODE=${SHIP_MODE:-ship} -> per-service verb: $SHIP_VERB"

# ── Disk headroom guard (before any container is touched) ────────
# Build-only shipping never touches the VM; every other verb pulls images onto it.
if [ "$SHIP_VERB" != "ship-build" ]; then
  # shellcheck source=cloud-ship-disk-headroom.sh
  . "$_DISPATCH_DIR/cloud-ship-disk-headroom.sh"
  # Floor per VM: vms.<host>.gha.min_free_gb in config.json (-> build-gha.json), env wins, default 5.
  # The big floor protects a FULL ship (it pulls a fresh image for most services: ~8 GB on
  # oci-apps). A scoped ship of a few services needs a few hundred MB, so it must not be
  # refused by it: the per-VM floor applies from SHIP_FULL_MIN_SERVICES (default 8) services
  # up; below that the default 5 GB floor applies.
  _VM_FLOOR="$(jq -r --arg vm "$VM" '.vms[$vm].min_free_gb // empty' "$GHA_CONFIG" 2>/dev/null || true)"
  if [ -n "$FILTER" ]; then _N_SHIP=1
  elif [ -n "${CHANGED_DIRS:-}" ]; then _N_SHIP="$(printf '%s\n' $CHANGED_DIRS | grep -c .)"
  else _N_SHIP="$TOTAL"; fi
  _FLOOR="$(ship_effective_floor "${_N_SHIP:-0}" "$_VM_FLOOR" "${RUNNER_ENVIRONMENT:-}")"
  # #2096 P3: what fills the VM, read-only, logged next to the headroom line (never fails the ship)
  ship_disk_report "$VM" || true
  ship_disk_headroom_guard "$VM" "${SHIP_MIN_FREE_GB:-$_FLOOR}" || exit 1
fi

# ── Per-service worker (runs in background) ──────────────────────
RESULTS_DIR=$(mktemp -d)

# Deployed-sha markers (cloud-ship-deployed-sha.sh): the last SUCCESSFULLY
# deployed a_solutions commit per service, on the VM. Read once, used below to
# retry a service the diff calls unchanged but whose last deploy failed.
_DS_HELPER="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/cloud-ship-deployed-sha.sh"
_DEPLOY_HEAD="$(git -C "$REPO_ROOT/a_solutions" rev-parse HEAD 2>/dev/null || true)"
_MARKERS=""
# Read for EVERY verb, ship-build included (#1989): the Build job decides what to build, and when it skipped
# a service as "unchanged" that the Deploy job then retried (last deploy failed), the retry pulled an image
# nobody had built (cloudy-ai-claude-api: provenance STALE, Ship 46145186814). step_docker still skips a
# rebuild when the registry image carries the source hash, so a marker-retry that is already built is cheap.
if [ -n "$_DEPLOY_HEAD" ]; then
  _MARKERS="$(bash "$_DS_HELPER" read "$VM")"
fi
export _DS_HELPER _DEPLOY_HEAD SSH_OPTS VM

# #2105: the Build job runs WITHOUT WireGuard (no WG_PRIVATE_KEY, by design), so the read above cannot reach the VM
# there and the markers are empty: the Build skipped as "unchanged" what the Deploy job (which does see the markers)
# retried, and Deploy then pulled images nobody had built (am-api / c3-public-api / cloudy-all-api, provenance STALE).
# Build must therefore decide from something it can see: the registry image's io.cloud.src-hash against the source
# hash the provenance check computes (the engine's src-fresh verb). Probes run in parallel (config blob only).
_REG_STALE="$RESULTS_DIR/.registry-stale"; : > "$_REG_STALE"
if [ "$SHIP_VERB" = "ship-build" ] && [ -n "$CHANGED_DIRS" ]; then
  _probe_list="$RESULTS_DIR/.probe-list"; : > "$_probe_list"
  while IFS='|' read -r _pd _pn; do
    [ -n "$_pd" ] || continue
    if [ -n "$FILTER" ] && [ "$_pd" != "$FILTER" ] && [ "$_pn" != "$FILTER" ]; then continue; fi
    case " $CHANGED_DIRS " in *" $_pd "*) continue ;; esac
    [ -f "a_solutions/${_pd}/build.sh" ] && echo "$_pd" >> "$_probe_list"
  done <<< "$SERVICES"
  if [ -s "$_probe_list" ]; then
    echo "registry provenance probe: $(grep -c . "$_probe_list") service(s) the diff calls unchanged"
    export REG_PROBE_OUT="$_REG_STALE"
    xargs -a "$_probe_list" -P "${SHIP_PROBE_PAR:-12}" -I{} bash -c '
      r="$(bash "$_DS_HELPER" registry-stale "a_solutions/$1/build.sh")" && echo "$1|$r" >> "$REG_PROBE_OUT"; true' _ {}
  fi
fi

ship_one() {
  local dir="$1" name="$2"
  local log_file="$RESULTS_DIR/${name}.log"
  local svc_start
  svc_start=$(date +%s)

  {
    echo "── Ship: $name ($dir) [$SHIP_VERB] ──"

    BUILD_SH="a_solutions/${dir}/build.sh"
    if [ ! -f "$BUILD_SH" ]; then
      echo "SKIP $name (no build.sh)"
      echo "skip" > "$RESULTS_DIR/${name}.status"
      echo "0" > "$RESULTS_DIR/${name}.dur"
      return 0
    fi

    # A delayed run must not put its older compose and secrets over a newer deploy of this service.
    if [ "$SHIP_VERB" != "ship-build" ] && [ "${SHIP_NO_COALESCE:-}" != "true" ] && [ -n "$_MARKERS" ]; then
      if _why="$(bash "$_DS_HELPER" superseded "$REPO_ROOT/a_solutions" "$(bash "$_DS_HELPER" lookup "$_MARKERS" "$dir")" \
            "$_DEPLOY_HEAD" "$(bash "$_DS_HELPER" lookup "$_MARKERS" ".run/$dir")" "${GITHUB_RUN_ID:-}")"; then
        echo "SKIP $name (superseded: $_why)"
        echo "skip" > "$RESULTS_DIR/${name}.status"
        return 0
      fi
    fi

    if bash "$BUILD_SH" "$SHIP_VERB"; then
      echo "OK $name"
      echo "ok" > "$RESULTS_DIR/${name}.status"
      # Record the deployed sha only after a green deploy, so a failure is retried.
      if [ "$SHIP_VERB" != "ship-build" ] && [ -n "$_DEPLOY_HEAD" ]; then
        ssh $SSH_OPTS "$VM" "mkdir -p ~/.ship-deployed/.run && printf %s '$_DEPLOY_HEAD' > ~/.ship-deployed/$dir && printf %s '${GITHUB_RUN_ID:-}' > ~/.ship-deployed/.run/$dir" 2>/dev/null || true
      fi
    else
      echo "FAIL $name (exit $?)"
      echo "fail" > "$RESULTS_DIR/${name}.status"
    fi
  } 2>&1 | stdbuf -oL sed "s/^/[$name] /" | tee "$log_file"

  echo "$(( $(date +%s) - svc_start ))" > "$RESULTS_DIR/${name}.dur"
}

# ── Launch services in parallel (xargs-based) ────────────────────
SHIP_CMDS=$(mktemp)

while IFS='|' read -r dir name; do
  if [ -n "$FILTER" ] && [ "$dir" != "$FILTER" ] && [ "$name" != "$FILTER" ]; then
    continue
  fi

  # Exact token match against the space-delimited list, NOT a substring grep.
  # `grep -q "$dir"` matched any dir whose name is a prefix of a changed one, and
  # build-gha.json has three such pairs today: infra-net_wireguard-mesh inside
  # infra-net_wireguard-mesh-ws-tunnel, infra-sec_caddy inside
  # infra-sec_caddy-public, user-ai_kg-store inside user-ai_kg-store-pub. Shipping
  # caddy every time caddy-public changed is a deploy — a container teardown and
  # recreate — of a service nobody touched. cloud-ship-orchestrate-vm.sh has always
  # used the token form and documents the same reasoning; this path, the one GHA
  # actually runs, did not.
  _changed=0
  case " $CHANGED_DIRS " in *" $dir "*) _changed=1 ;; esac
  if [ -n "$CHANGED_DIRS" ] && [ "$_changed" -eq 0 ] && [ -n "$_MARKERS" ]; then
    _mk="$(bash "$_DS_HELPER" lookup "$_MARKERS" "$dir")"
    if bash "$_DS_HELPER" retry "$REPO_ROOT/a_solutions" "$dir" "$_mk" "$_DEPLOY_HEAD" >/dev/null; then
      echo "RETRY $name (changed since last deployed ${_mk:0:12}; last deploy did not succeed)"
      _changed=1
    fi
  fi
  if [ -n "$CHANGED_DIRS" ] && [ "$_changed" -eq 0 ] && [ "$SHIP_VERB" = "ship-build" ]; then
    _rs="$(awk -F'|' -v d="$dir" '$1==d {print $2; exit}' "$_REG_STALE")"
    # same rule as the marker retry: an unlisted service is only added from a tree that is still main's
    if [ -n "$_rs" ] && bash "$_DS_HELPER" current "$REPO_ROOT/a_solutions" "$dir" "$_DEPLOY_HEAD"; then
      echo "RETRY $name (diff says unchanged, but the registry image is $_rs)"
      _changed=1
    fi
  fi
  if [ -n "$CHANGED_DIRS" ] && [ "$_changed" -eq 0 ]; then
    echo "SKIP $name (unchanged)"
    echo "skip" > "$RESULTS_DIR/${name}.status"
    echo "0" > "$RESULTS_DIR/${name}.dur"
    continue
  fi

  echo "$dir|$name" >> "$SHIP_CMDS"
done <<< "$SERVICES"

export -f ship_one
export RESULTS_DIR
# SHIP_VERB is read INSIDE ship_one, which runs in the xargs-spawned `bash -c`
# subshells below — those inherit only EXPORTED vars. Without this the workers
# saw an empty SHIP_VERB and ran `bash build.sh ""` → the engine's ${1:-all}
# default (`all` = build dist + secrets, NO step_docker, NO deploy). Measured
# 2026-08-26 (runs 32952457089/32953636810): the split's build job never
# rebuilt the image and the deploy job never deployed, both green — the
# per-service header even printed the tell, `[]` where `[$SHIP_VERB]` should be.
export SHIP_VERB

cat "$SHIP_CMDS" | xargs -P "$MAX_PARALLEL" -I{} bash -c '
  IFS="|" read -r dir name <<< "{}"
  ship_one "$dir" "$name"
'
rm -f "$SHIP_CMDS"

# ── Post-parallel: clean up pre-staged cloud-data files ─────────
if [ -n "${CLOUD_DATA_PRESTAGED:-}" ]; then
  for t in $CLOUD_DATA_PRESTAGED; do
    REL=$(realpath --relative-to="$REPO_ROOT" "$t" 2>/dev/null || true)
    [ -n "$REL" ] && git -C "$REPO_ROOT" reset HEAD "$REL" 2>/dev/null || true
    rm -f "$t"
  done
fi

# ── Clean up after ourselves: drop the images this ship replaced ──
# Only where the VM was touched; a failed service must not skip it (its OLD image is still
# referenced by its container, so it is kept, and everything else stays tidy).
if [ "$SHIP_VERB" != "ship-build" ] && command -v ship_prune_replaced_images >/dev/null 2>&1; then
  ship_prune_replaced_images "$VM" || true
fi

# ── Collect results ──────────────────────────────────────────────
OK=0; FAIL=0; SKIP=0

while IFS='|' read -r dir name; do
  [ -n "$FILTER" ] && [ "$dir" != "$FILTER" ] && [ "$name" != "$FILTER" ] && continue
  status=$(cat "$RESULTS_DIR/${name}.status" 2>/dev/null || echo "fail")
  dur=$(cat "$RESULTS_DIR/${name}.dur" 2>/dev/null || echo "0")
  case "$status" in
    ok)   OK=$((OK + 1)) ;;
    skip) SKIP=$((SKIP + 1)) ;;
    *)    FAIL=$((FAIL + 1)) ;;
  esac
  TRACE_SERVICES=$(jq --arg n "$name" --arg d "$dir" --arg s "$status" --argjson dur "$dur" \
    '. + [{"name":$n,"dir":$d,"status":$s,"duration_s":$dur}]' <<< "$TRACE_SERVICES")
done <<< "$SERVICES"

rm -rf "$RESULTS_DIR"

echo ""
echo "═══════════════════════════════════════════════"
echo "Ship → $VM: $OK ok, $FAIL failed, $SKIP skipped (of $TOTAL)"

# ── Write trace JSON ─────────────────────────────────────────────
# TRACE_DIR env var: set by GHA template (-v mount), fallback for CLI/Dagu
RUN_DUR=$(( $(date +%s) - RUN_START ))
RUN_STATUS="success"; [ "$FAIL" -gt 0 ] && RUN_STATUS="failure"

TRACE_DIR="${TRACE_DIR:-$REPO_ROOT/1_cicd/dist/reports/traces-gha}"
mkdir -p "$TRACE_DIR"

jq -n \
  --arg vm "$VM" \
  --arg run_id "${GITHUB_RUN_ID:-local}" \
  --arg run_url "https://github.com/${GITHUB_REPOSITORY:-local}/actions/runs/${GITHUB_RUN_ID:-0}" \
  --arg sha "${GITHUB_SHA:-$(git rev-parse --short HEAD 2>/dev/null || echo unknown)}" \
  --arg trigger "${GITHUB_EVENT_NAME:-manual}" \
  --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --argjson dur "$RUN_DUR" \
  --argjson total "$TOTAL" \
  --argjson ok "$OK" \
  --argjson fail "$FAIL" \
  --argjson skip "$SKIP" \
  --arg status "$RUN_STATUS" \
  --argjson services "$TRACE_SERVICES" \
  '{vm:$vm,run_id:$run_id,run_url:$run_url,sha:$sha,trigger:$trigger,ts:$ts,duration_s:$dur,total:$total,ok:$ok,fail:$fail,skip:$skip,status:$status,services:$services}' \
  > "$TRACE_DIR/${VM}.json"

echo "Trace written: $TRACE_DIR/${VM}.json"

[ "$FAIL" -gt 0 ] && exit 1
exit 0
