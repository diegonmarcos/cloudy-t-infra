#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/scripts/cloud-ship-container-engine.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# Shebang is bash, not sh, ON PURPOSE. This engine sources the
# cloud-ship-container-step-*.sh scripts, which use bash-only constructs
# (`read -ra` arrays, `<<<` here-strings, `< <(...)` process substitution).
# Under a dash /bin/sh every service build.sh — all 72 symlink to this file —
# died at the first `.` with "Syntax error: redirection unexpected". It only
# went unnoticed because CI runs inside cloud-builder, where /bin/sh is bash.
# ╔══════════════════════════════════════════════════════════════════╗
# ║ Container Engine — dispatcher + config                          ║
# ║                                                                  ║
# ║ Symlinked as build.sh in each service directory.                ║
# ║ All behavior driven by build.json — zero hardcoded names.       ║
# ║ Steps are sourced from cloud-ship-container-step-*.sh files.    ║
# ╚══════════════════════════════════════════════════════════════════╝
set -e

# Auto-confirm guardrail prompts (BLOCKED tier is never bypassed)
export BUILDSH_GUARDRAIL=1

# Shared node_modules — ESM resolution needs NODE_PATH
export NODE_PATH="${NODE_PATH:-$HOME/.node_modules/node_modules}"

SERVICE_DIR="$(cd "$(dirname "$0")" && pwd)"
SERVICE_NAME="$(basename "$SERVICE_DIR" | sed 's/^[a-z]*-[a-z]*_//')"
SRC_DIR="$SERVICE_DIR/src"
DIST_DIR="$SERVICE_DIR/dist"
CONFIG="$SERVICE_DIR/build.json"

# ── Full-run logging: mirror EVERY verb's output to build.log ─────────
# Matches the HM engine's BUILD_LOG_FILE convention. Self-reexec once through
# `tee` so ALL output is captured — not just log() lines but raw step output
# too (the status table, ssh passthrough, docker compose logs). Guard env var
# prevents infinite recursion; exit code preserved via .build-rc so drift/fail
# codes still propagate. build.log is gitignored fleet-wide.
BUILD_LOG_FILE="$SERVICE_DIR/build.log"
if [ -z "${BUILD_LOG_ACTIVE:-}" ]; then
    export BUILD_LOG_ACTIVE=1
    : > "$BUILD_LOG_FILE"
    _rcfile="$(mktemp)"   # tmp, not SERVICE_DIR — no git-tracking risk
    # set +e around the wrapped call: with errexit ON, a non-zero inner exit
    # (e.g. status drift) aborts the { } group BEFORE `echo $?` runs, leaving
    # _rcfile empty → `exit ""` → bash coerces to 2, mangling the real code.
    # Re-invoke via absolute path through sh: $0 may be a bare relative name
    # ("build.sh") not on PATH, so `"$0"` alone fails "command not found".
    set +e
    # bash, not sh: this re-exec is what actually runs the build, so calling it
    # with sh reintroduced dash regardless of the shebang above.
    { bash "$SERVICE_DIR/$(basename "$0")" "$@" 2>&1; echo $? > "$_rcfile"; } | tee -a "$BUILD_LOG_FILE"
    _rc="$(cat "$_rcfile" 2>/dev/null)"; [ -z "$_rc" ] && _rc=0
    rm -f "$_rcfile"
    exit "$_rc"
fi

# ── Config reader (node primary, python3 fallback) ────────────────────
get_config() {
    [ ! -f "$CONFIG" ] && return 0
    if command -v node >/dev/null 2>&1; then
        node -e "const c=require('$CONFIG'); const v='$1'.split('.').reduce((o,k)=>o&&o[k],c); process.stdout.write(String(v||''))"
    elif command -v python3 >/dev/null 2>&1; then
        python3 -c "import json; c=json.load(open('$CONFIG')); v=$( echo "'$1'.split('.')" | sed "s/'/\"/g" ); r=c; exec('for k in v: r=r.get(k,{})'); print(r if isinstance(r,str) else '',end='')"
    fi
}

# JSON array reader → newline-separated values
get_config_array() {
    [ ! -f "$CONFIG" ] && return 0
    if command -v node >/dev/null 2>&1; then
        node -e "const c=require('$CONFIG'); const v='$1'.split('.').reduce((o,k)=>o&&o[k],c); if(Array.isArray(v)) v.forEach(i=>console.log(i))"
    elif command -v python3 >/dev/null 2>&1; then
        python3 -c "
import json; c=json.load(open('$CONFIG'))
v = c
for k in '$1'.split('.'):
    v = v.get(k, {}) if isinstance(v, dict) else {}
if isinstance(v, list):
    for i in v: print(i)
"
    fi
}

# JSON object reader for lifecycle actions → JSON lines
get_lifecycle() {
    [ ! -f "$CONFIG" ] && return 0
    if command -v node >/dev/null 2>&1; then
        node -e "
const c=require('$CONFIG');
const v=(c.lifecycle||{})['$1'];
if(Array.isArray(v)) v.forEach(a=>console.log(JSON.stringify(a)));
"
    elif command -v python3 >/dev/null 2>&1; then
        python3 -c "
import json; c=json.load(open('$CONFIG'))
for a in c.get('lifecycle',{}).get('$1',[]):
    print(json.dumps(a))
"
    fi
}

# ── Load config ───────────────────────────────────────────────────────
if [ -f "$CONFIG" ]; then
    DEPLOY_HOST="$(get_config deploy.host)"
    DEPLOY_PATH="$(get_config deploy.remote_path)"
    DOCKER_REGISTRY="$(get_config docker.registry)"
    DOCKER_IMAGE="$(get_config docker.image)"
    DOCKER_FILE="$(get_config docker.dockerfile)"
    DOCKER_BINARY="$(get_config docker.binary)"
    DOCKER_BINARY_NAME="$(get_config docker.binary_name)"
    DOCKER_PLATFORM="$(get_config docker.platform)"
    DOCKER_ARCH="$(get_config docker.arch)"
    # Backgrounded sub-shells (step_configs_push &, step_docker &) need these
    # in their environment. Without export, ${DOCKER_ARCH:-} in the subshell
    # evaluates to empty → configs image gets built for the GHA runner's
    # arch (amd64) instead of the target VM's arch (arm64 for oci-apps)
    # → "exec format error" when the VM pulls + runs it on deploy.
    export DOCKER_ARCH DOCKER_REGISTRY DOCKER_IMAGE DOCKER_PLATFORM SERVICE_NAME DIST_DIR COMPOSE_FILE SERVICE_DIR DEPLOY_HOST DEPLOY_PATH
    SEQUENTIAL_RESTART="$(get_config deploy.sequential_restart)"
    COMPOSE_FLAGS="$(get_config deploy.compose_flags)"
    ESCAPE_DOLLARS="$(get_config secrets.escape_dollars)"
    JWKS_FILE="$(get_config secrets.jwks_file)"
    JWKS_DEST="$(get_config secrets.jwks_dest)"
    PRESERVE_SYMLINKS="$(get_config build.preserve_symlinks)"
    INCLUDE_CLOUD_DATA="$(get_config build.include_cloud_data)"
    COMPOSE_PRE_HOOK="$(get_config compose.pre_hook)"
    COMPOSE_POST_HOOK="$(get_config compose.post_hook)"
    COMPOSE_CUSTOM="$(get_config compose.custom)"
    WRANGLER_DEPLOY="$(get_config deploy.wrangler)"
    WRANGLER_SECRETS_PUSH="$(get_config deploy.wrangler_secrets)"
    WRANGLER_SECRET_DROP="$(get_config_array deploy.wrangler_secret_drop)"
    TERRAFORM_DEPLOY="$(get_config deploy.terraform)"
    TERRAFORM_TFVARS_TEMPLATE="$(get_config terraform.tfvars_template)"
    BUILD_COPY_ONLY="$(get_config build.copy_only)"
fi

# ── Profile system: CLOUD_PROFILE selects active topology ────────────
if [ -n "${CLOUD_PROFILE:-}" ]; then
    PROFILE_JSON="$SERVICE_DIR/../../build_${CLOUD_PROFILE}.json"
    if [ -f "$PROFILE_JSON" ]; then
        P_HOST=$(node -e "const f=require('$PROFILE_JSON');const s=(f.services||{})['$SERVICE_NAME'];process.stdout.write(s&&s.deploy&&s.deploy.host||'')")
        if [ -n "$P_HOST" ]; then
            DEPLOY_HOST="$P_HOST"
            FORCE_DEPLOY=1
        else
            log "PROFILE[$CLOUD_PROFILE]: $SERVICE_NAME not in profile — skipping"
            exit 0
        fi
    fi
fi

# ── Layout version detection (v1 flat vs v2 categorised) ─────────────
# v2: layout_version == 2 → compose at dist/compose/docker-compose.yml
# v1: legacy flat layout    → compose at dist/docker-compose.yml
#
# Detection order — first match wins:
#   1) dist/manifest.json._meta.layout_version  (post-build truth)
#   2) src/flake.nix imports _shared/engine.nix (source-side signal — needed
#      for FIRST-EVER ship, when dist/ doesn't exist yet)
#   3) v1 fallback
#
# Idempotent function — call at engine init for standalone subcommands like
# `compose`, and again after step_build so the post-build truth wins.
detect_layout() {
    LAYOUT_V2=0
    COMPOSE_FILE="$DIST_DIR/docker-compose.yml"
    REMOTE_COMPOSE_REL="docker-compose.yml"

    # 1) Prefer dist/manifest.json (authoritative once built)
    if [ -f "$DIST_DIR/manifest.json" ] && command -v jq >/dev/null 2>&1; then
        # v1 manifest is an array; ._meta on array would crash under set -e.
        if jq -e 'type == "object"' "$DIST_DIR/manifest.json" >/dev/null 2>&1; then
            LV=$(jq -r '._meta.layout_version // 1' "$DIST_DIR/manifest.json" 2>/dev/null || echo 1)
            if [ "$LV" = "2" ]; then
                LAYOUT_V2=1
                COMPOSE_FILE="$DIST_DIR/compose/docker-compose.yml"
                REMOTE_COMPOSE_REL="compose/docker-compose.yml"
                export LAYOUT_V2 COMPOSE_FILE REMOTE_COMPOSE_REL
                return 0
            fi
        fi
    fi

    # 2) Fall back to src/flake.nix import — required for first-ever ship,
    #    where step_build has not yet produced dist/manifest.json. Every v2
    #    service imports `../../_shared/engine.nix`; v1 services do not.
    if [ -f "$SRC_DIR/flake.nix" ] && grep -q "_shared/engine.nix" "$SRC_DIR/flake.nix" 2>/dev/null; then
        LAYOUT_V2=1
        COMPOSE_FILE="$DIST_DIR/compose/docker-compose.yml"
        REMOTE_COMPOSE_REL="compose/docker-compose.yml"
    fi

    export LAYOUT_V2 COMPOSE_FILE REMOTE_COMPOSE_REL
}

detect_layout

# ── Compose image-ref rewrite (PLAN-ghcr-artifacts.md item 3) ─────────────
# compose.nix bakes each service's image ref as a literal Nix-interpolated
# string AT BUILD TIME (`binariesImage = ".../${name}-binaries:latest"`,
# `image = binariesImage;`) — there is no runtime templating, so a
# reproducible deploy pointer (digest or git-sha12, known only AFTER
# step_docker pushes) has to be a post-render text rewrite of the already-
# generated $COMPOSE_FILE, not a Nix change.
#
# Three-tier fallback, exactly per the plan:
#   1. DEPLOY_IMAGE_DIGEST (sha256:<hex>) set  -> image@sha256:<hex>
#   2. else DEPLOY_IMAGE_SHA12 set              -> image:<sha12>
#   3. else                                     -> unchanged (:latest)
#
# Dormant today: nothing in the current single-job `ship` pipeline sets
# either env var, so this is a no-op and deploys stay on :latest exactly as
# before (behaviour-neutral canary, per the plan's rollout section). Items
# 2/4 are what will start exporting DEPLOY_IMAGE_DIGEST for the new split
# deploy job. Recomputes the image name the same way step_docker does
# (DOCKER_REGISTRY/DOCKER_IMAGE are loaded once at engine startup above) —
# step_docker's own FULL_IMAGE/BINARIES_IMAGE are local to its subshell and
# don't survive into the parent engine process.
rewrite_compose_image_refs() {
    [ -f "$COMPOSE_FILE" ] || return 0
    _RCI_FULL="${DOCKER_REGISTRY:+$DOCKER_REGISTRY/}$DOCKER_IMAGE"
    case "${_RCI_FULL:-}" in ""|null) return 0 ;; esac
    _RCI_BIN="${_RCI_FULL%-binaries}-binaries"

    if [ -n "${DEPLOY_IMAGE_DIGEST:-}" ]; then
        case "$DEPLOY_IMAGE_DIGEST" in
            sha256:*) ;;
            *) log_warn "DEPLOY_IMAGE_DIGEST='$DEPLOY_IMAGE_DIGEST' doesn't look like sha256:<hex> — leaving $COMPOSE_FILE unchanged"; return 0 ;;
        esac
        log "Rewriting compose image refs -> @${DEPLOY_IMAGE_DIGEST} ($COMPOSE_FILE)"
        sed -i \
            -e "s#${_RCI_BIN}:latest#${_RCI_BIN}@${DEPLOY_IMAGE_DIGEST}#g" \
            -e "s#${_RCI_FULL}:latest#${_RCI_FULL}@${DEPLOY_IMAGE_DIGEST}#g" \
            "$COMPOSE_FILE"
    elif [ -n "${DEPLOY_IMAGE_SHA12:-}" ]; then
        log "Rewriting compose image refs -> :${DEPLOY_IMAGE_SHA12} ($COMPOSE_FILE)"
        sed -i \
            -e "s#${_RCI_BIN}:latest#${_RCI_BIN}:${DEPLOY_IMAGE_SHA12}#g" \
            -e "s#${_RCI_FULL}:latest#${_RCI_FULL}:${DEPLOY_IMAGE_SHA12}#g" \
            "$COMPOSE_FILE"
    fi
    # else: no-op — :latest unchanged, identical to today.
}

# ── A deploy pulls the image of ITS OWN source, never whatever :latest became ──
# A run can wait hours for its lane; by then newer runs have moved :latest. Pulling it put a newer image next to
# this run's older compose and secrets. So the compose is pinned to the digest of the image built from this run's
# source: what this run's Build recorded (tag run-<id>-<arch>, built or judged unchanged there), else the image
# built from the same source hash (tag src-<hash>), else :latest while it still carries that source.
# PINNED_SRC_HASH is then the source the provenance check holds the running container to.
#   _registry_image_info <ref>  stdout "<src-hash label> <digest>"; rc 1 = not in the registry, rc 2 = cannot ask
_registry_image_info() {
    local ref="$1" err img man a="${DOCKER_ARCH:-amd64}"
    err="$(mktemp)"
    if ! img="$(docker buildx imagetools inspect --format '{{json .Image}}' "$ref" 2>"$err")"; then
        if grep -qiE 'not found|404|manifest unknown|no such manifest|name unknown' "$err"; then rm -f "$err"; return 1; fi
        rm -f "$err"; return 2
    fi
    man="$(docker buildx imagetools inspect --format '{{json .Manifest}}' "$ref" 2>"$err")" || { rm -f "$err"; return 2; }
    rm -f "$err"
    printf '%s %s\n' "$(printf '%s' "$img" | jq -r --arg a "$a" --arg l "$IMAGE_SRC_HASH_LABEL" \
        '[.. | objects | select(has("config"))] as $c | ([$c[] | select(.architecture == $a)] + $c)[0].config.Labels[$l] // "-"')" \
        "$(printf '%s' "$man" | jq -r '.digest // empty')"
}

pin_source_image() {
    [ -f "$COMPOSE_FILE" ] || return 0
    case "${DOCKER_IMAGE:-}" in ""|null) return 0 ;; esac
    local full want repo tag info rc label digest found rtag="" 
    PINNED_SRC_HASH=""
    [ -n "${GITHUB_RUN_ID:-}" ] && rtag="run-${GITHUB_RUN_ID}-${DOCKER_ARCH:-amd64}" && rtag="${rtag//,/-}"
    full="${DOCKER_REGISTRY:+$DOCKER_REGISTRY/}$DOCKER_IMAGE"
    want="$(docker_src_hash "${DOCKER_ARCH:-amd64}")"
    for repo in "${full%-binaries}-binaries" "$full"; do
        grep -qF -- "$repo:latest" "$COMPOSE_FILE" || continue
        found=""
        for tag in $rtag "src-$want" latest; do
            rc=0; info="$(_registry_image_info "$repo:$tag")" || rc=$?
            if [ "$rc" -eq 2 ]; then log_warn "pin: cannot read $repo:$tag from the registry; leaving :latest (the provenance check still judges the result)"; return 0; fi
            [ "$rc" -eq 0 ] || continue
            label="${info%% *}"; digest="${info#* }"
            # an unlabelled legacy image cannot be matched by source; the provenance check judges it by date
            if [ "$label" = "-" ]; then log_warn "pin: $repo:$tag has no source label; leaving :latest"; return 0; fi
            if [ -n "$digest" ] && { [ "$tag" = "$rtag" ] || [ "$label" = "$want" ]; }; then found="$digest"; PINNED_SRC_HASH="$label"; break; fi
        done
        [ -n "$found" ] || { log_error "pin: no image of $repo carries this run's source ($want); refusing to deploy a different one"; return 1; }
        sed -i "s#${repo}:latest#${repo}@${found}#g" "$COMPOSE_FILE"
        log "pin: $repo@${found} (tag $tag, source $PINNED_SRC_HASH)"
    done
}

# SSH multiplexing: one connection reused across all steps, kept alive 120s
SSH_OPTS="-o ControlMaster=auto -o ControlPath=/tmp/ssh-mux-%r@%h:%p -o ControlPersist=120 -o ServerAliveInterval=15 -o ServerAliveCountMax=8"
# ponytail: ConnectTimeout+BatchMode were missing here while the home-manager
# engine has had both since day one. Without ConnectTimeout an unreachable VM
# blocks in the TCP connect, so ssh_with_retry's attempt 2 never returns:
# stalwart -> oci-mail on 2026-08-28 logged one "ssh exit 255 attempt 1/3" at
# 19:17:25 and then NOTHING until the 80-minute GHA action cap killed the job.
# SSH_DETACH_MAX (7200s) can't bound it either — it is longer than the job cap.
# 15s matches cloud-ship-nix-homemanager-engine.sh; BatchMode stops a password
# prompt hanging a non-interactive runner for the same reason.
SSH_OPTS="$SSH_OPTS -o ConnectTimeout=15 -o BatchMode=yes"

# SSH override hooks (used during VM cutover before DNS/alias points to new IP)
# SSH_HOST_OVERRIDE=<ip>          → -o HostName=<ip>
# SSH_KEY_OVERRIDE=<keyfile>      → -o IdentityFile=<keyfile> + IdentitiesOnly=yes
# SSH_USER_OVERRIDE=<user>        → -o User=<user>
if [ -n "${SSH_HOST_OVERRIDE:-}" ]; then
    SSH_OPTS="$SSH_OPTS -o HostName=${SSH_HOST_OVERRIDE}"
fi
if [ -n "${SSH_KEY_OVERRIDE:-}" ]; then
    SSH_OPTS="$SSH_OPTS -o IdentityFile=${SSH_KEY_OVERRIDE} -o IdentitiesOnly=yes"
fi
if [ -n "${SSH_USER_OVERRIDE:-}" ]; then
    SSH_OPTS="$SSH_OPTS -o User=${SSH_USER_OVERRIDE}"
fi
export SSH_OPTS
# Make rsync (called bare in some steps) honor SSH_OPTS via standard env var
export RSYNC_RSH="ssh $SSH_OPTS"

# Binary name for deploy payload (default: SERVICE_NAME-binary)
: "${DOCKER_BINARY_NAME:=${SERVICE_NAME}-binary}"

# Age key — use dotfile symlink set up by vault/build.sh setup system
: "${SOPS_AGE_KEY_FILE:=$HOME/.config/sops/age/keys.txt}"
export SOPS_AGE_KEY_FILE

log() { printf "[%s] %s\n" "$(date '+%H:%M:%S')" "$1"; }
log_warn() { printf "\033[0;33m[%s] WARNING: %s\033[0m\n" "$(date '+%H:%M:%S')" "$1"; }
log_error() { printf "\033[0;31m[%s] ERROR: %s\033[0m\n" "$(date '+%H:%M:%S')" "$1"; }

# ── Declared container names, or a hard failure ───────────────────────
# The ONE reader of build.json containers{}.container_name. Both the status
# step and the compose deploy step go through here; neither may re-derive the
# list with its own jq expression.
#
# Debt #20/L3 — why this is a function and not an inline jq call. Both steps
# used to run, verbatim:
#
#     _cnames="$(jq -r '.containers[]?.container_name // empty' build.json 2>/dev/null)"
#
# containers{} is a MAP, and `.containers[]?` iterates its VALUES. The `?` only
# suppresses "cannot iterate" — it does NOT make the body total. So a value that
# is not an object (infra-db_postlite carried a "_doc_*" note string in the map)
# makes `.container_name` abort the whole program mid-stream. jq then:
#   • has already written the names it emitted BEFORE the bad entry to stdout,
#   • writes the reason to stderr — which `2>/dev/null` deleted,
#   • exits 5 — which `$(...)` on the right-hand side of an assignment discards,
#     so even `set -e` never saw it.
# The caller received a SHORT list and a success status. STATUS and, worse,
# DEPLOY both operated on 3 of postlite's 8 running containers and reported
# green. That is a silent wrong answer, not a crash.
#
# A deploy that silently covers part of a service is worse than one that
# refuses, so a malformed entry is now NAMED and FATAL rather than filtered:
# filtering would let the typo live forever, and the entry the engine skips is
# exactly the container nobody notices is unmanaged. jq validates the whole map
# before emitting anything, so a failure yields no partial list to act on.
declared_container_names() {
    _dcn_file="$1"
    if [ ! -f "$_dcn_file" ]; then
        log_error "declared_container_names: no such build.json: $_dcn_file"
        return 1
    fi
    # No 2>/dev/null, and the exit status is checked: those two omissions ARE
    # the bug. stderr is folded into the capture so the reason reaches the log.
    _dcn_out="$(jq -r '
        (.containers // {})
        | to_entries
        | (map(select(.value | type != "object") | .key)) as $malformed
        | if ($malformed | length) > 0
          then error("containers{} entries are not objects: "
                     + ($malformed | join(", "))
                     + " — a note belongs BESIDE containers{} as a sibling"
                     + " _doc_containers key, never as an entry inside it")
          else (map(.value.container_name // empty) | .[])
          end
    ' "$_dcn_file" 2>&1)" || {
        log_error "build.json unusable — refusing to act on a partial container list: $_dcn_file"
        log_error "  $_dcn_out"
        return 1
    }
    printf '%s\n' "$_dcn_out"
}

# ── SSH/rsync transport-blip retry helpers ────────────────────────────
# Single-shot SSH/rsync calls fail the entire ship pipeline when the
# runner host has transient SSH unreachability (WG flap, sshd MaxStartups
# bursts, brief sshd restarts). These helpers retry on transport-level
# failures only — real remote-command exit codes propagate unchanged.
#
# Tunables: $SSH_RETRY_N (default 3), $SSH_RETRY_BACKOFF (default 5).
# Set in callers from build-workflows.json (.probe.retries +
# .probe.backoff_seconds) for the full runners path; defaults work for
# the deploy/health steps that don't read the workflows registry.
ssh_with_retry() {
    _swr_n="${SSH_RETRY_N:-3}"
    _swr_bo="${SSH_RETRY_BACKOFF:-5}"
    _swr_attempt=0
    _swr_ec=0
    while [ "$_swr_attempt" -le "$_swr_n" ]; do
        # `&& x || y` (not a bare call + $?) — this file runs under `set -e`, and
        # a bare failing `ssh` here is untested, so errexit killed the whole ship
        # ON THE FIRST 255 and this retry loop never iterated. It only ever
        # retried at `if ! ssh_with_retry ...` call sites, where errexit is
        # suspended. Bare call sites — including the pull/down/up PAYLOAD in
        # cloud-ship-container-step-deploy-compose.sh — died instantly instead
        # (c3-public-api → oci-analytics, 2026-08-02: exit 255 mid-layer-extract
        # with no retry warning logged; and worse, a 255 landing between `down`
        # and `up` left the container removed and never recreated).
        ssh $SSH_OPTS "$@" && _swr_ec=0 || _swr_ec=$?
        [ "$_swr_ec" -eq 0 ] && return 0
        # Exit 255 = SSH-level error (timeout / reset). Retry.
        # Other exit codes = remote command failed; do NOT retry.
        if [ "$_swr_ec" -ne 255 ]; then
            return "$_swr_ec"
        fi
        _swr_attempt=$((_swr_attempt + 1))
        if [ "$_swr_attempt" -le "$_swr_n" ]; then
            log_warn "ssh exit 255 attempt ${_swr_attempt}/${_swr_n} — retry in ${_swr_bo}s"
            sleep "$_swr_bo"
        fi
    done
    return "$_swr_ec"
}

# ── Run a LONG remote command without holding one ssh session open for it ──
# The recurring `exit 255` mid-deploy shares one structural cause: a
# multi-minute step (image pull + extract) keeps a single ssh stream open, and
# that channel is nearly idle while the VM extracts layers (image bytes come
# from GHCR direct, not through ssh). Whatever drops it — a wg blip on the CI
# runner's tunnel, a stateful middlebox, sshd side — the whole deploy dies with
# it, and a ControlMaster mux cannot save it: the master IS that connection.
# (c3-public-api → oci-analytics, 2026-08-02: extract stalled at 12.32/26.16MB,
# 78s of silence, then 255. sshd logged no disconnect; the exact trigger is NOT
# established — this fix removes the dependency on the session surviving at all
# rather than betting on diagnosing it.)
#
# So: upload the script, launch it DETACHED (setsid+nohup ⇒ survives our
# disconnect), then POLL a result-marker with short commands. A dropped poll
# just reconnects while the work keeps running, and the returned code is the
# REAL remote exit code (`echo $? > rc`), never ssh's transport 255.
# Same pattern already proven for home-manager activation
# (cloud-ship-nix-homemanager-step-deploy-activate.sh, 2026-06-24).
ssh_run_detached() {
    _srd_host="$1"; _srd_payload="$2"; _srd_label="${3:-remote}"
    # Shorter probes than the mux default: we WANT a dead poll to fail fast and
    # reconnect rather than block for the full keepalive budget.
    _srd_ka="-o ServerAliveInterval=20 -o ServerAliveCountMax=6 -o ConnectTimeout=20"
    _srd_tag="ship-$(echo "$_srd_label" | tr -c 'A-Za-z0-9_.-' '-')-$$"
    _srd_sh="/tmp/${_srd_tag}.sh"
    _srd_log="/tmp/${_srd_tag}.log"
    _srd_rc="/tmp/${_srd_tag}.rc"
    _srd_timeout="${SSH_DETACH_TIMEOUT:-900}"

    # 1) Upload the payload as a script (short transfer — retry on transport 255).
    _srd_u=1
    for _srd_t in 1 2 3 4 5; do
        printf '%s\n' "$_srd_payload" \
            | ssh $SSH_OPTS $_srd_ka "$_srd_host" "cat > '$_srd_sh'" && _srd_u=0 || _srd_u=$?
        [ "$_srd_u" -eq 0 ] && break
        [ "$_srd_u" -ne 255 ] && return "$_srd_u"
        log_warn "${_srd_label}: upload dropped (255) — retry ${_srd_t}/5"
        sleep $(( 5 * _srd_t ))
    done
    [ "$_srd_u" -eq 0 ] || return "$_srd_u"

    # 2) Launch detached. Reparented to init and I/O-detached, so this ssh
    #    returns immediately and may even drop right after without harm.
    _srd_l=1
    for _srd_t in 1 2 3; do
        ssh $SSH_OPTS $_srd_ka "$_srd_host" \
            "rm -f '$_srd_rc'; setsid nohup bash -c 'bash \"$_srd_sh\" > \"$_srd_log\" 2>&1; echo \$? > \"$_srd_rc\"' >/dev/null 2>&1 </dev/null & echo started" \
            >/dev/null && _srd_l=0 || _srd_l=$?
        [ "$_srd_l" -eq 0 ] && break
        [ "$_srd_l" -ne 255 ] && return "$_srd_l"
        log_warn "${_srd_label}: launch dropped (255) — retry ${_srd_t}/3"
        sleep $(( 5 * _srd_t ))
    done
    [ "$_srd_l" -eq 0 ] || return "$_srd_l"

    # 3) Poll for the rc marker. Transport failures here are non-fatal by design.
    #
    # The deadline is an IDLE timeout, not a wall-clock one: each poll also
    # reads the remote log's size, and any growth resets the clock. A first
    # pull of a multi-GB image (cgc-mcp is ~4.5G) extracts layers for well
    # over 15 minutes while streaming progress the whole time — a flat
    # wall-clock limit killed those deploys mid-extraction and left the
    # service down, which is worse than waiting. A genuinely wedged remote
    # still fails, because a wedged process stops writing. SSH_DETACH_MAX is
    # the absolute ceiling so a process that chatters forever can't hang CI.
    _srd_w=0          # seconds since the remote last produced output
    _srd_elapsed=0    # total seconds waited
    _srd_max="${SSH_DETACH_MAX:-7200}"
    # Clamp the ceiling to the time the CI step actually has left. The default
    # 7200s is DOUBLE ship.yml's 80-min step budget, so on a slow VM the loop
    # could never reach its own limit: GHA SIGKILLed the step instead, which
    # killed the poller AND the remote deploy with it, and printed a bare
    # "step timed out" rather than the remote log tail. Worse, that failure
    # mode is a livelock — a first-ever multi-GB pull restarts from zero every
    # run and never finishes (cloud-cgc-pub-mcp, 2026-08-22: `docker compose
    # pull` ran 69 min extracting an 863MB layer, was killed 11 min short, and
    # cached nothing). Clamping lets the loop exit first, report honestly, and
    # leave the detached remote process running so the NEXT run finds the pull
    # already done. Same pattern as the build-dispatch poll clamp.
    if [ -n "${SHIP_DEADLINE_EPOCH:-}" ]; then
        _srd_left=$((SHIP_DEADLINE_EPOCH - $(date +%s) - 120))
        [ "$_srd_left" -lt 60 ] && _srd_left=60
        if [ "$_srd_left" -lt "$_srd_max" ]; then
            log "  ↳ ${_srd_label}: detach ceiling clamped ${_srd_max}s → ${_srd_left}s (ship deadline)"
            _srd_max=$_srd_left
        fi
    fi
    _srd_size=""
    _srd_rcval=""
    while [ "$_srd_w" -lt "$_srd_timeout" ] && [ "$_srd_elapsed" -lt "$_srd_max" ]; do
        # One round trip for both probes: "<rc>|<log size>".
        _srd_probe=$(ssh $SSH_OPTS $_srd_ka "$_srd_host" \
            "cat '$_srd_rc' 2>/dev/null; printf '|'; wc -c < '$_srd_log' 2>/dev/null" 2>/dev/null || true)
        _srd_rcval=$(printf '%s' "${_srd_probe%%|*}" | tr -d ' \n')
        _srd_new=$(printf '%s' "${_srd_probe#*|}" | tr -d ' \n')
        case "$_srd_rcval" in
            "" | *[!0-9]*) ;;   # not finished (or poll dropped) — keep waiting
            *) break ;;
        esac
        sleep 5
        _srd_elapsed=$(( _srd_elapsed + 5 ))
        if [ -n "$_srd_new" ] && [ "$_srd_new" != "$_srd_size" ]; then
            _srd_size="$_srd_new"   # remote is still working — reset the idle clock
            _srd_w=0
        else
            _srd_w=$(( _srd_w + 5 ))
        fi
    done

    # 4) Ship the remote output back so CI logs still show pull/up progress.
    ssh $SSH_OPTS $_srd_ka "$_srd_host" "cat '$_srd_log' 2>/dev/null" 2>/dev/null || true
    # Only clean up once the remote actually FINISHED (rc present). If we gave up
    # first, the detached process is still working — deleting its script and log
    # would blind the next run and the operator both. Leaving them is harmless:
    # each launch uses a fresh $$-tagged name, and the files are in /tmp.
    case "$_srd_rcval" in
        "" | *[!0-9]*)
            log_warn "${_srd_label}: leaving /tmp/${_srd_tag}.{sh,log,rc} on $_srd_host — remote may still be running"
            ;;
        *)
            ssh $SSH_OPTS $_srd_ka "$_srd_host" "rm -f '$_srd_sh' '$_srd_log' '$_srd_rc'" >/dev/null 2>&1 || true
            ;;
    esac

    case "$_srd_rcval" in
        "" | *[!0-9]*)
            if [ "$_srd_elapsed" -ge "$_srd_max" ]; then
                log_error "${_srd_label}: no exit code after ${_srd_elapsed}s (absolute ceiling ${_srd_max}s) — treating as failure"
            else
                log_error "${_srd_label}: no output for ${_srd_timeout}s (${_srd_elapsed}s elapsed) — treating as failure"
            fi
            return 124
            ;;
    esac
    return "$_srd_rcval"
}

rsync_with_retry() {
    _rwr_n="${SSH_RETRY_N:-3}"
    _rwr_bo="${SSH_RETRY_BACKOFF:-5}"
    _rwr_attempt=0
    _rwr_ec=0
    while [ "$_rwr_attempt" -le "$_rwr_n" ]; do
        # Same errexit trap as ssh_with_retry above — bare `rsync` under `set -e`
        # aborted the ship before the retry loop could run.
        rsync "$@" && _rwr_ec=0 || _rwr_ec=$?
        [ "$_rwr_ec" -eq 0 ] && return 0
        # rsync exit 12/30/255 = transport error (broken pipe, conn-reset,
        # ssh error). Retry. Other codes (perm, disk, partial) = real.
        case "$_rwr_ec" in
            12|30|255) ;;
            *) return "$_rwr_ec" ;;
        esac
        _rwr_attempt=$((_rwr_attempt + 1))
        if [ "$_rwr_attempt" -le "$_rwr_n" ]; then
            log_warn "rsync exit ${_rwr_ec} attempt ${_rwr_attempt}/${_rwr_n} — retry in ${_rwr_bo}s"
            sleep "$_rwr_bo"
        fi
    done
    return "$_rwr_ec"
}

# Global error handler: print step name on failure ONLY.
# Captures $? FIRST (any subsequent command resets it), then fires the
# error log only when actually exiting non-zero. Without the exit-status
# guard the trap fires on every successful exit too, with whatever $?
# happens to be (often 0 from a preceding subshell), producing the
# misleading "Step <last-step> failed (exit 0)" message that for hours
# masked real silent successes vs real failures across the engine.
# CURRENT_STEP is set by each step but never cleared between steps —
# kept that way intentionally, the exit-status guard now does the work.
CURRENT_STEP=""
DOCKER_IMAGE_CHANGED=""
# #1873: the same handler also settles a fail-closed cutover. While CUTOVER_ARMED is set (from
# step_compose until step_cutover_gate passed), a non-zero exit restores every container the
# compose payload parked (cutover_restore, cloud-ship-container-step-deploy-cutover.sh). TERM/INT
# (a cancelled or timed-out job) exit through it too, so a cancel mid-cutover is restored.
# _ENGINE_TMP_FILES replaces the EXIT trap step_compose used to install for its temp script,
# which silently dropped this handler.
CUTOVER_ARMED=""
_ENGINE_TMP_FILES=""
_engine_on_exit() {
    _exit_status=$?
    if [ -n "${CURRENT_STEP:-}" ] && [ "$_exit_status" -ne 0 ]; then log_error "Step '$CURRENT_STEP' failed (exit $_exit_status)"; fi
    if [ -n "${CUTOVER_ARMED:-}" ] && [ "$_exit_status" -ne 0 ] && command -v cutover_restore >/dev/null 2>&1; then
        CUTOVER_ARMED=""
        cutover_restore || log_error "cutover: RESTORE FAILED: check the parked containers on $DEPLOY_HOST by hand"
    fi
    # #2343 a ship that ends without closing its window failed: close it, so the outage alerts at once
    if command -v ship_window_close >/dev/null 2>&1; then ship_window_close "$([ "$_exit_status" -eq 0 ] && echo true || echo false)"; fi
    [ -z "${_ENGINE_TMP_FILES:-}" ] || rm -f $_ENGINE_TMP_FILES
    return "$_exit_status"
}
trap _engine_on_exit EXIT
trap 'exit 143' TERM
trap 'exit 130' INT

# ── Source all step files ─────────────────────────────────────────────
# Steps are in the same directory as this engine (1_cicd/src/scripts/)
STEPS_DIR="$(cd "$(dirname "$(readlink -f "$0" 2>/dev/null || echo "$0")")" && pwd)"
# Shared lib: stamps every dist/ artifact with the GENERATED-FILE banner.
# Template + prefix map live in 9_others/src/generated-header.json.
INJECT_HEADER="$STEPS_DIR/../../../9_others/src/inject-header.sh"
ENGINE_NAME="1_cicd/src/scripts/cloud-ship-container-engine.sh"
export INJECT_HEADER ENGINE_NAME
# Source step files — tolerate any missing step (graceful degradation).
# A step file may be absent inside cloud-builder when its /root/git/cloud-infra
# clone is older than the engine's expected fileset (e.g. cloud-builder
# image baked before a new step script landed in the cloud repo, and the
# entrypoint's sync silently failed). Without `-f` guards, a missing file
# aborts the engine before it even prints the service name. Failure mode
# proven 2026-04-27 ship run 24994988037 — verify-secret-consumption.sh
# absent → 2 services failed before any step ran.
for _step in \
    cloud-ship-fleet-token.sh \
    cloud-ship-container-step-build-docker.sh \
    cloud-ship-container-step-build-configs.sh \
    cloud-ship-container-step-build-nix.sh \
    cloud-ship-container-step-docs.sh \
    cloud-ship-container-step-secrets-decrypt.sh \
    cloud-ship-container-step-verify-secret-consumption.sh \
    cloud-ship-container-step-verify-dist-leaks.sh \
    cloud-ship-container-step-deploy-rsync.sh \
    cloud-ship-container-step-deploy-compose.sh \
    cloud-ship-container-step-deploy-drain.sh \
    cloud-ship-container-step-deploy-run-hold.sh \
    cloud-ship-container-step-deploy-health.sh \
    cloud-ship-container-step-deploy-cutover.sh \
    cloud-ship-container-step-deploy-hitless.sh \
    cloud-ship-container-step-ship-window.sh \
    cloud-ship-container-step-image-gc.sh \
    cloud-ship-container-step-status.sh \
    cloud-ship-container-step-logs.sh \
    cloud-ship-container-step-runtime.sh \
    cloud-ship-container-step-lifecycle.sh \
    cloud-ship-container-step-wrangler.sh \
    cloud-ship-container-step-wrangler-logs.sh \
    cloud-ship-container-step-terraform-apply.sh \
    cloud-ship-container-step-terraform-plan.sh \
    cloud-ship-container-step-terraform-import.sh \
    cloud-ship-container-step-clean.sh \
    cloud-ship-container-step-build-compose.sh; do
    if [ -f "$STEPS_DIR/$_step" ]; then
        # shellcheck disable=SC1090
        . "$STEPS_DIR/$_step"
    else
        log_warn "step file missing — skipping: $_step (engine drift; bump cloud-builder image)"
    fi
done
unset _step

# ── Build phase (PLAN-ghcr-artifacts.md item 2) ────────────────────────
# Extracted verbatim from the `ship` verb's Phase 1+2+2.5 so `ship` (build
# AND deploy, today's single-job path) and the new `ship-build` verb
# (build+push only, no deploy — for the split ship.yml build job) run the
# EXACT SAME code. Never duplicate this logic at a call site.
_ship_build_phase() {
    # ── Phase 1: BUILD (sequential — nix build produces dist/) ──
    rm -f "$SERVICE_DIR/.image-changed"
    step_build
    # #862: fail the build (before any push/deploy) when the committed dist/
    # is not what src/ renders to. Guarded: an older builder image may lack it.
    if command -v step_verify_committed_dist >/dev/null 2>&1; then
        step_verify_committed_dist || exit 1
    fi

    # ── Phase 2: 4 PARALLEL JOBS (docker + configs + compose-build + secrets) ──
    log "═══ Parallel: docker + configs-push + compose-build + secrets ═══"

    step_docker &
    PID_DOCKER=$!

    step_configs_push &
    PID_CONFIGS=$!

    step_compose_build &
    PID_IMAGE=$!

    step_secrets &
    PID_SECRETS=$!

    # Wait for all 4
    FAIL=0
    wait $PID_DOCKER   || { log_error "docker build failed"; exit 1; }
    wait $PID_CONFIGS  || { log_warn "configs-push failed"; FAIL=$((FAIL+1)); }
    wait $PID_IMAGE    || { log_warn "compose-build failed"; FAIL=$((FAIL+1)); }
    # Secrets is NOT a best-effort artifact and must never share the tolerance
    # budget below with configs-push and compose-build. step_build_nix wipes
    # $DIST_DIR at its start, so a failed decrypt leaves NO dist/.secrets at
    # all — and the rest of the ship then actively destroys the working copy on
    # the VM: step_deploy finds nothing to scp, its manifest reconciler sees
    # .secrets present in the old manifest but absent from the new one and
    # `rm -f`s it on the host, and step_compose (which runs unconditionally,
    # by design, so a shed stack always gets `up`'d again) restarts every
    # service against a now-missing env_file. A ship that logged one tolerated
    # warning took services down. Exit here — before Phase 3 deploy and before
    # any compose step can run.
    wait $PID_SECRETS  || { log_error "secrets failed — aborting ship before deploy/compose (secrets are not best-effort)"; exit 1; }
    [ $FAIL -gt 1 ] && { log_error "Too many parallel jobs failed ($FAIL/2)"; exit 1; }

    log "═══ Parallel jobs done ═══"

    # Read image-changed signal from background step_docker
    if [ -f "$SERVICE_DIR/.image-changed" ]; then
        DOCKER_IMAGE_CHANGED=true
        rm -f "$SERVICE_DIR/.image-changed"
    fi

    # $COMPOSE_FILE (rendered in Phase 1) and any digest/sha (pushed by
    # step_docker in Phase 2, just joined above) are both available now —
    # this is the earliest point both exist. See the function's own
    # comment for the fallback tiers; dormant unless a caller exports
    # DEPLOY_IMAGE_DIGEST or DEPLOY_IMAGE_SHA12 (nothing does yet in the
    # `ship` — single-job — path; the split build job doesn't deploy at
    # all, so this is a harmless no-op there too).
    rewrite_compose_image_refs

    # ── Phase 2.5: VERIFY secret consumption (warn-mode in Phase 0) ──
    # Runs after both step_build (dist/configs/, dist/docker-compose.yml) AND
    # step_secrets (dist/.secrets*) have produced the artifacts the gate scans.
    # Mode is warn until repo-wide cleanup completes (Phase 8 flips to fail).
    step_verify_secrets || log_warn "verify-secrets reported offenders (warn mode)"
}

# ── deploy.retired_hosts (#2063): a service declared ABSENT on a host ────
# build.json `deploy.retired_hosts: ["<host>", ...]` says the service must not run on that host (owner
# order 2026-12-09, option 1-A: hub services off gcp-proxy for the e2-micro move). Ship never honoured
# `enabled: false`, and vm-images-pull-up.sh resurrects every /opt/containers/*/ without a .retired marker
# (that is how postlite-* came back on 2026-11-30). So on a retired host every deploying verb brings the
# service's containers DOWN instead: compose down --remove-orphans (named volumes stay, bind-mounted data
# is never touched), docker rm -f of any same-named stray, the .retired marker written, then a check that
# no declared container is left. No build, no image push, no compose up, no liveness gate. ship-reconcile
# skips the host for this service (expected-absent, not drift). Un-retire = remove the host from the list;
# deploy-rsync clears the marker on the next real deploy. Test: 9_others/src/test/test_retired_hosts.sh.
service_retired_on_host() {
    [ -n "${DEPLOY_HOST:-}" ] && [ -f "$CONFIG" ] || return 1
    jq -e --arg h "$DEPLOY_HOST" '(.deploy.retired_hosts // []) | index($h) != null' "$CONFIG" >/dev/null 2>&1
}

step_retire_from_host() {
    CURRENT_STEP="retire-from-host"
    log "═══ $SERVICE_NAME is retired from $DEPLOY_HOST (deploy.retired_hosts): containers DOWN, data kept ═══"
    [ -n "$DEPLOY_PATH" ] || { log_error "deploy.retired_hosts needs deploy.remote_path"; return 1; }
    _rfh_names="$(declared_container_names "$CONFIG")" || return 1
    # Refuse BEFORE touching anything when the remote compose project also runs a container this
    # build.json does not declare (e.g. postlite-authelia, authelia's sidecar, lives in the postlite
    # project on the hub): a project-wide down would take it out, and the .retired marker would stop
    # discovery from ever starting it again. Such a service must first drop the retired containers from
    # its rendered compose; only a project made of declared containers alone is retired here.
    _rfh_proj="$(basename "$DEPLOY_PATH" | tr '[:upper:]' '[:lower:]')"
    # An unreachable host is an error, never an empty project; ssh_with_retry's retry warnings go to
    # stdout, so only lines shaped like container names count (run 48292116726 read its own warning
    # lines as "undeclared containers").
    if ! _rfh_inproj="$(ssh_with_retry "$DEPLOY_HOST" "bash -c 'docker ps -a --filter label=com.docker.compose.project=$_rfh_proj --format {{.Names}}'" 2>/dev/null)"; then
        log_error "cannot list compose project '$_rfh_proj' on $DEPLOY_HOST (ssh failed) — nothing was touched"
        return 1
    fi
    _rfh_inproj="$(printf '%s\n' "$_rfh_inproj" | grep -E '^[A-Za-z0-9][A-Za-z0-9_.-]*$' || true)"
    _rfh_foreign=""
    for _rfh_c in $_rfh_inproj; do
        printf '%s\n' $_rfh_names | grep -Fxq "$_rfh_c" || _rfh_foreign="$_rfh_foreign $_rfh_c"
    done
    if [ -n "$_rfh_foreign" ]; then
        log_error "compose project '$_rfh_proj' on $DEPLOY_HOST also runs undeclared container(s):$_rfh_foreign — refusing to retire (nothing was touched)"
        return 1
    fi
    for _rfh_n in $_rfh_names; do
        ssh_with_retry "$DEPLOY_HOST" "bash -c 'docker rm -f \"$_rfh_n\" >/dev/null 2>&1 || true'" || true
    done
    if ssh_with_retry "$DEPLOY_HOST" "bash -c 'test -f \"$DEPLOY_PATH/$REMOTE_COMPOSE_REL\"'" 2>/dev/null; then
        _compose_remote "down --remove-orphans" || { log_error "compose down failed on $DEPLOY_HOST"; return 1; }
    fi
    ssh_with_retry "$DEPLOY_HOST" "bash -c 'mkdir -p \"$DEPLOY_PATH\" && date -Is > \"$DEPLOY_PATH/.retired\"'" \
        || { log_error "could not write $DEPLOY_HOST:$DEPLOY_PATH/.retired (discovery would resurrect it)"; return 1; }
    _rfh_left=""
    for _rfh_n in $_rfh_names; do
        if ssh_with_retry "$DEPLOY_HOST" "bash -c 'docker ps -a --format {{.Names}} | grep -Fxq \"$_rfh_n\"'" 2>/dev/null; then
            _rfh_left="$_rfh_left $_rfh_n"
        fi
    done
    [ -z "$_rfh_left" ] || { log_error "still present on $DEPLOY_HOST after retire:$_rfh_left"; return 1; }
    log "retired from $DEPLOY_HOST: $(echo $_rfh_names) absent, .retired marker written"
}

# A MOVED service (#2063, hub services to oci-apps): deploy.host is the new home and deploy.retired_hosts
# names the old one(s). After the new home is up and has passed step_health + step_cutover_gate, every
# OTHER listed host is retired with the same step (compose down, data kept, .retired marker, absence
# check), one subshell per host so DEPLOY_HOST stays the new home. A failure fails the ship: the old copy
# would otherwise keep running beside the new one (and vm-images-pull-up.sh would resurrect it).
retired_other_hosts() {
    [ -f "$CONFIG" ] || return 0
    jq -r --arg h "${DEPLOY_HOST:-}" '(.deploy.retired_hosts // [])[] | select(. != $h)' "$CONFIG" 2>/dev/null || true
}

# The Ship deploy job writes an ssh alias for its own VM only (cloud-builder entrypoint: SSH_ALIAS), so
# the old host usually has no alias there (run 48292116726: ssh exit 255 to gcp-proxy). When `ssh -G`
# does not resolve the old host to another name, its wg0 address and user come from the fleet GHA
# config (1_cloud-configs/dist/build-gha.json, the same data ship.yml reads), and the key is the deploy
# alias's own IdentityFile (one fleet deploy key). Prints extra ssh -o options; empty when an alias exists.
retired_host_ssh_opts() {
    _rho_vm="$1"
    _rho_hn="$(ssh -G "$_rho_vm" 2>/dev/null | awk '$1=="hostname"{print $2; exit}')"
    if [ -n "$_rho_hn" ] && [ "$_rho_hn" != "$_rho_vm" ]; then return 0; fi
    _rho_gha="${RETIRE_GHA_CONFIG:-$SERVICE_DIR/../../1_cloud-configs/dist/build-gha.json}"
    _rho_ip="$(jq -r --arg v "$_rho_vm" '.vms[$v].wg_ip // empty' "$_rho_gha" 2>/dev/null)"
    _rho_user="$(jq -r --arg v "$_rho_vm" '.vms[$v].user // empty' "$_rho_gha" 2>/dev/null)"
    if [ -z "$_rho_ip" ] || [ -z "$_rho_user" ]; then
        log_error "no ssh alias for $_rho_vm and no wg_ip/user for it in $_rho_gha"
        return 1
    fi
    # ssh -G lists the default identities too (~/.ssh/id_rsa, ...), unexpanded and often first, so
    # take every listed file that exists (~ expanded); run 48299383182 offered none and was refused.
    _rho_keys=""
    for _rho_k in $(ssh -G "$DEPLOY_HOST" 2>/dev/null | awk '$1=="identityfile"{print $2}'); do
        case "$_rho_k" in "~/"*) _rho_k="$HOME/${_rho_k#\~/}" ;; esac
        if [ -f "$_rho_k" ]; then _rho_keys="$_rho_keys -o IdentityFile=$_rho_k"; fi
    done
    # StrictHostKeyChecking=no as in the deploy alias the cloud-builder entrypoint writes: the runner has
    # no known_hosts entry for the old host and BatchMode turns the prompt into a refusal (run 48301527443).
    printf -- '-o HostName=%s -o User=%s -o StrictHostKeyChecking=no' "$_rho_ip" "$_rho_user"
    if [ -n "$_rho_keys" ]; then printf -- '%s -o IdentitiesOnly=yes' "$_rho_keys"; fi
    printf '\n'
}

# #2124: a host declared standby (cloud-infra config.json vms.<id>.wg_role == "standby", e.g. gcp-proxy
# after its GCP project was suspended) is out of path and unreachable by declaration: retiring an old copy
# there is skipped (logged), never attempted. Attempting it would fail every deploy of a service that lists
# it in deploy.retired_hosts, and its old wg_ip may now belong to another VM (10.0.0.1 moved to the hub).
host_is_standby() {
    _his_cfg="${RETIRE_CONFIG_JSON:-${SERVICE_DIR:-.}/../../config.json}"
    [ -f "$_his_cfg" ] || return 1
    jq -e --arg h "$1" '[.vms[]? | select(.ssh_alias == $h and .wg_role == "standby")] | length > 0' "$_his_cfg" >/dev/null 2>&1
}

step_retire_moved_hosts() {
    _rmh_hosts="$(retired_other_hosts)"
    [ -n "$_rmh_hosts" ] || return 0
    for _rmh_h in $_rmh_hosts; do
        if host_is_standby "$_rmh_h"; then
            log "═══ $SERVICE_NAME: old copy on $_rmh_h left as is — $_rmh_h is declared standby (#2124), not reachable ═══"
            continue
        fi
        log "═══ $SERVICE_NAME moved to $DEPLOY_HOST: retiring the old copy on $_rmh_h ═══"
        _rmh_opts="$(retired_host_ssh_opts "$_rmh_h")" \
            || { log_error "$SERVICE_NAME is up on $DEPLOY_HOST but there is no ssh route to $_rmh_h"; return 1; }
        ( DEPLOY_HOST="$_rmh_h"; SSH_OPTS="$SSH_OPTS $_rmh_opts"; step_retire_from_host ) \
            || { log_error "$SERVICE_NAME is up on $DEPLOY_HOST but could not be retired from $_rmh_h"; return 1; }
    done
}

# ── Main ─────────────────────────────────────────────────────────────
echo "========================================"
echo "  Build: $SERVICE_NAME"
echo "========================================"

if service_retired_on_host; then
    case "${1:-all}" in
        ship|redeploy|rollout|compose|up|deploy)
            # #2124: a host declared standby (config.json wg_role) is stopped and unreachable by declaration
            if host_is_standby "$DEPLOY_HOST"; then
                log "═══ $SERVICE_NAME is retired from $DEPLOY_HOST, which is declared standby (#2124): nothing to reach, left as is ═══"; exit 0
            fi
            step_retire_from_host; exit $? ;;
        ship-build|docker|push|pull|restart|configs-push|compose-build|health)
            log "$SERVICE_NAME is retired from $DEPLOY_HOST (deploy.retired_hosts) — '$1' skipped"; exit 0 ;;
    esac
fi

case "${1:-all}" in
    docker)   step_docker ;;
    push)     step_docker ;;   # alias: build image + push to GHCR
    build)    step_build; step_verify_dist_leaks ;;
    docs)     step_docs ;;
    secrets)  step_secrets ;;
    verify)   step_verify_secrets ;;
    deploy)   step_deploy ;;
    compose)  ship_window_open; CUTOVER_ARMED=1; step_compose; step_cutover_gate; CUTOVER_ARMED="" ;;
    up)       ship_window_open; CUTOVER_ARMED=1; step_compose; step_cutover_gate; CUTOVER_ARMED="" ;;   # alias: pull + up -d --no-build on VM
    pull)     step_pull ;;
    down)     step_down ;;
    restart)  step_restart ;;
    retire)   step_retire ;;   # decommission: containers down (volumes persist) + git mv folder → z_archive
    compose-build) step_compose_build ;;
    configs-push) step_configs_push ;;
    health)   step_health ;;
    status)   step_status ;;
    src-fresh) step_src_fresh; exit $? ;;   # #2105: registry image vs source hash, no VM access (Build job)
    logs)
        # Wrangler services stream Cloudflare Worker logs; all others tail the
        # VM container logs. Single arm — a duplicate `logs)` case would be
        # dead code (first match wins).
        if [ "$WRANGLER_DEPLOY" = "true" ]; then
            shift; step_wrangler_logs "$@"
        else
            LOGS_TAIL="${2:-100}"; LOGS_FOLLOW="${3:-}"; step_logs
        fi
        ;;
    all)      step_build; step_docs; step_secrets; step_verify_secrets; step_verify_dist_leaks ;;
    ship)
        # Runner: where to build Docker images (auto, local, oci-apps, gha)
        RUNNER="${2:-auto}"

        # Special cases: wrangler/terraform have their own flow.
        # NOTE: must `exit 0` (not `break`) — `break` is a no-op outside
        # a loop, so the case-arm continued into the standard pipeline,
        # double-running step_build + step_secrets.
        if [ "$WRANGLER_DEPLOY" = "true" ]; then
            step_build; step_secrets; step_verify_dist_leaks; step_wrangler; exit 0
        fi
        if [ "$TERRAFORM_DEPLOY" = "true" ]; then
            step_build; step_secrets; step_terraform; exit 0
        fi

        # ── Phase 1+2+2.5: build + push images, render configs/secrets ──
        # Shared with the `ship-build` verb (PLAN-ghcr-artifacts.md item 2) —
        # see _ship_build_phase's own definition, never duplicate this here.
        _ship_build_phase

        # ── Phase 3: DEPLOY TO VM (skip if unchanged) ──
        NEW_HASH=$(find "$DIST_DIR" -type f -exec sha256sum {} \; 2>/dev/null | sort | sha256sum | cut -c1-16)
        if [ -n "$DEPLOY_HOST" ] && [ -n "$DEPLOY_PATH" ]; then
            OLD_HASH=$(ssh $SSH_OPTS "$DEPLOY_HOST" "cat '$DEPLOY_PATH/.dist-hash' 2>/dev/null" 2>/dev/null || true)
        else
            OLD_HASH=$(cat "$SERVICE_DIR/.dist-hash" 2>/dev/null || true)
        fi
        # Check secrets hash
        SECRETS_CHANGED=""
        if [ -f "$SERVICE_DIR/.secrets-hash-new" ]; then
            NEW_SECRETS_HASH=$(cat "$SERVICE_DIR/.secrets-hash-new")
            if [ -n "$DEPLOY_HOST" ] && [ -n "$DEPLOY_PATH" ]; then
                OLD_SECRETS_HASH=$(ssh $SSH_OPTS "$DEPLOY_HOST" "cat '$DEPLOY_PATH/.secrets-hash' 2>/dev/null" 2>/dev/null || true)
            else
                OLD_SECRETS_HASH=$(cat "$SERVICE_DIR/.secrets-hash" 2>/dev/null || true)
            fi
            [ "$NEW_SECRETS_HASH" != "$OLD_SECRETS_HASH" ] && SECRETS_CHANGED=true
        fi
        # Container-presence probing used to live here (fail-safe force-redeploy
        # when `docker compose ps` didn't match `config --services`). Removed
        # 2026-07-08: it became redundant once step_compose was decoupled to
        # ALWAYS run (see comment below) — that alone already guarantees a shed
        # or stopped stack gets `up`'d again, with no probe required. Worse, the
        # probe was actively harmful: it made two independent SSH round-trips
        # and only checked the exit status of the first (EXPECTED) — a flaky or
        # slow SSH call for the second (RUNNING) silently came back empty and
        # was indistinguishable from "container confirmed down", which forced
        # CONFIG_CHANGED=true and therefore step_compose's destructive
        # `--force-recreate`. On 2026-07-08 this fired on an already-healthy
        # `caddy` container (a transient probe hiccup right after a prior ship
        # run), tore it down via force-recreate, and the following `docker
        # compose up` then failed with a genuine SSH/rsync error — leaving
        # caddy completely absent (outage across every service behind it).
        # Deleting the probe removes the false-positive source entirely; real
        # config/image/secrets changes still force recreate via the checks
        # below, and step_compose's unconditional `up -d` still heals any
        # container that is actually missing, without ever needing `--force-recreate`
        # for that case (compose starts missing containers on a plain `up -d`
        # regardless of the recreate flag — recreate only matters for containers
        # that are already running with stale image/config).
        #
        # ── Config-change gate — governs the rsync (step_deploy) ONLY. ──
        # step_compose (up) is decoupled below and ALWAYS runs. This is the
        # negation of the historical skip-gate: rsync only when the dist hash
        # moved, the image was rebuilt, secrets changed, or a redeploy is forced.
        CONFIG_CHANGED=""
        if [ "$OLD_HASH" != "$NEW_HASH" ] || [ -z "$NEW_HASH" ] || [ -n "$DOCKER_IMAGE_CHANGED" ] || [ -n "$SECRETS_CHANGED" ] || [ -n "${FORCE_DEPLOY:-}" ]; then
            CONFIG_CHANGED=true
        fi

        # (a) rsync configs to the VM — skip when nothing changed (cheap +
        #     desirable). FORCE_DEPLOY still forces it.
        if [ -n "$CONFIG_CHANGED" ]; then
            step_deploy
        else
            log "Config unchanged, no secrets change — skipping rsync (step_deploy)"
        fi

        # (b) docker compose up -d — ALWAYS runs, decoupled from the gate above.
        # WHY unconditional: coupling `up` to the config-change gate meant a
        # container STOPPED out-of-band (load-shedder killing docker, VM reboot)
        # with UNCHANGED source was never `up`'d again, so `build.sh ship` (the
        # documented shed-recovery) was a silent no-op — gcp-proxy's whole stack
        # (authelia, redis, hickory-dns, introspect-proxy, c3-analytics-api,
        # caddy) sat Exited while two ship re-dispatches reported success
        # (2026-06). `up -d` starts stopped containers; step_compose derives its
        # recreate/pull policy from $DOCKER_IMAGE_CHANGED + $CONFIG_CHANGED, so on
        # an unchanged stack this is a near-no-op that still heals a shed stack.
        # #1873: armed from here; a failure up to step_cutover_gate restores parked containers.
        ship_window_open
        CUTOVER_ARMED=1
        step_compose

        # Persist hashes AFTER compose succeeds (Bug #2 fix) so future runs still
        # detect unchanged config and skip the rsync. Idempotent when unchanged.
        echo "$NEW_HASH" > "$SERVICE_DIR/.dist-hash"
        if [ -n "$DEPLOY_HOST" ] && [ -n "$DEPLOY_PATH" ]; then
            ssh $SSH_OPTS "$DEPLOY_HOST" "echo '$NEW_HASH' > '$DEPLOY_PATH/.dist-hash'" 2>/dev/null || true
        fi
        if [ -f "$SERVICE_DIR/.secrets-hash-new" ]; then
            cp "$SERVICE_DIR/.secrets-hash-new" "$SERVICE_DIR/.secrets-hash"
            if [ -n "$DEPLOY_HOST" ] && [ -n "$DEPLOY_PATH" ]; then
                ssh $SSH_OPTS "$DEPLOY_HOST" "echo '$NEW_SECRETS_HASH' > '$DEPLOY_PATH/.secrets-hash'" 2>/dev/null || true
            fi
            rm -f "$SERVICE_DIR/.secrets-hash-new"
        fi

        # ── Phase 4: HEALTH GATE (rollout status --watch analogue) ──
        # ship previously ended after compose with only a 3s `docker ps`
        # glance in step_compose — a crash-looping or unhealthy container
        # still reported a green ship. step_health waits for compose health
        # (HEALTH_TIMEOUT, default 120s) and FAILS LOUDLY on crash-loop /
        # unhealthy, dumping the last log lines. Skips cleanly when there is
        # no deploy target (local services).
        step_health
        # #1873: a container displaced by this deploy is deleted only once the new one owns the
        # real bound port and passes the declared probe; otherwise the EXIT handler restores it.
        step_cutover_gate
        ship_window_close true
        CUTOVER_ARMED=""
        step_retire_moved_hosts
        step_image_gc
        ;;
    ship-build)
        # Build + push images, render configs/secrets — NO deploy.
        # PLAN-ghcr-artifacts.md item 2: the split ship.yml `build` job calls
        # this (via cloud-ship-ci-builder-dispatch.sh SHIP_MODE=build) instead
        # of `ship`, so it never touches the VM/mesh at all. Wrangler/terraform
        # services have no separate image to build ahead of deploy — build.sh
        # ship already special-cases them before Phase 1; nothing to do here.
        if [ "$WRANGLER_DEPLOY" = "true" ] || [ "$TERRAFORM_DEPLOY" = "true" ]; then
            log "ship-build: no-op for wrangler/terraform services (ship handles their whole flow)"
            exit 0
        fi
        _ship_build_phase
        ;;
    wrangler) step_verify_dist_leaks; step_wrangler ;;
    terraform) step_build; step_secrets; step_terraform ;;
    tf-plan) shift; step_build; step_secrets; step_terraform_plan "$@" ;;
    tf-import) step_build; step_secrets; step_terraform_import ;;
    redeploy)
        # Render configs/secrets + deploy to VM — NO image rebuild. Existing
        # verb; PLAN-ghcr-artifacts.md item 2 reuses it unchanged for the
        # split ship.yml `deploy` job (via SHIP_MODE=deploy). Added
        # rewrite_compose_image_refs so a caller that exports
        # DEPLOY_IMAGE_DIGEST/DEPLOY_IMAGE_SHA12 gets a pinned pull here too —
        # dormant (same as the `ship`/`rollout` call sites) until item 4 wires
        # a real caller.
        #
        # FORCE PULL: redeploy is exactly "deploy whatever image is on GHCR now,
        # without rebuilding" — as the deploy half of the build/deploy split it
        # always follows a fresh push. But it never runs step_docker, so
        # DOCKER_IMAGE_CHANGED is unset; step_compose's gate then falls to
        # `--pull missing`, and a stale local :latest shadows the just-pushed
        # image forever. Measured 2026-08-26, run 32954725752: the build job
        # pushed cloud-cgc-pub-mcp-binaries@sha256:7d54a686 (octocode 0.22) yet
        # the deploy recreated the container from the box's cached :latest
        # (sha256:77b67615, octocode 0.12.2) — green run, wrong binary, needed a
        # manual `docker compose pull` to fix. Setting DOCKER_IMAGE_CHANGED here
        # makes the gate use `--pull always`; compose then recreates only the
        # services whose image or config actually moved. Until
        # item 3 pins by digest (DEPLOY_IMAGE_DIGEST) this is what makes the
        # split deploy actually deploy what build just built.
        DOCKER_IMAGE_CHANGED=1; export DOCKER_IMAGE_CHANGED
        step_build; step_secrets; rewrite_compose_image_refs; pin_source_image || exit 1
        ship_window_open; CUTOVER_ARMED=1; step_deploy; step_compose; step_health; ship_window_close true; step_cutover_gate; CUTOVER_ARMED=""
        step_retire_moved_hosts
        step_image_gc
        ;;
    rollout)  step_pull; rewrite_compose_image_refs; ship_window_open; CUTOVER_ARMED=1; step_compose; step_health; ship_window_close true; step_cutover_gate; CUTOVER_ARMED=""; step_retire_moved_hosts; step_image_gc ;;   # image-only reconcile, no rebuild
    clean)    rm -rf "$DIST_DIR" "$SERVICE_DIR/.result" "$SERVICE_DIR/.result-docs" "$SERVICE_DIR/.dist-hash"; log "Cleaned" ;;
    clean-remote) step_clean_remote "${2:-}" ;;
    *)
        # Try lifecycle command from build.json
        if [ -f "$CONFIG" ] && get_lifecycle "$1" | grep -q .; then
            run_lifecycle "$1"
        else
            echo "Usage: $0 [build|push|pull|up|down|restart|retire|deploy|compose|secrets|docs|health|status|logs|wrangler|all|ship|ship-build|rollout|redeploy|clean|clean-remote|<lifecycle>]"
            echo "  docker       Build + push Docker image"
            echo "  build        Build nix flake -> dist/"
            echo "  docs         Build documentation -> dist/docs/"
            echo "  secrets      Decrypt secrets -> dist/.secrets"
            echo "  deploy       Rsync dist/ -> VM (manifest-based, no --delete)"
            echo "  compose      Docker compose up on VM"
            echo "  health       Verify containers are healthy (post-deploy)"
            echo "  push         Alias of 'docker' — build image + push to GHCR"
            echo "  pull         Pull image(s) from GHCR onto the VM (no restart)"
            echo "  up           Alias of 'compose' — pull + up -d --no-build on VM"
            echo "  down         Stop + remove containers (named volumes persist)"
            echo "  restart      Restart containers in place (no pull, no recreate)"
            echo "  rollout      Image-only reconcile: pull + up + health (no rebuild)"
            echo "  status       Reconcile report: GHCR digest vs running + health + config drift"
            echo "  logs [tail] [follow]   Tail VM container logs (default 100 lines)"
            echo "  wrangler     Deploy Cloudflare Worker via wrangler"
            echo "  logs [since] [limit] [fmt]  Tail Cloudflare Worker observability logs (default: 15m, 100, pretty)"
            echo "  terraform    Terraform init + apply in dist/"
            echo "  tf-plan      build + secrets + terraform plan"
            echo "  tf-import    build + secrets + terraform import (from src/import.sh)"
            echo "  all          build + docs + secrets (default)"
            echo "  ship         build + docker + secrets + deploy + compose + health (skips if unchanged)"
            echo "  ship-build   build + docker + configs-push + compose-build + secrets — NO deploy"
            echo "  redeploy     build + secrets + deploy + compose + health (skip docker)"
            echo "  clean        Remove dist/ and build artifacts"
            echo "  clean-remote List non-manifest files on VM (--force to delete)"
            if [ -f "$CONFIG" ]; then
                LIFECYCLE_CMDS="$(node -e "const c=require('$CONFIG'); Object.keys(c.lifecycle||{}).forEach(k=>console.log('  '+k))" 2>/dev/null || python3 -c "import json; [print('  '+k) for k in json.load(open('$CONFIG')).get('lifecycle',{})]" 2>/dev/null)"
                if [ -n "$LIFECYCLE_CMDS" ]; then
                    echo ""
                    echo "Lifecycle commands:"
                    echo "$LIFECYCLE_CMDS"
                fi
            fi
        fi
        ;;
esac

CURRENT_STEP=""
log "Done."
