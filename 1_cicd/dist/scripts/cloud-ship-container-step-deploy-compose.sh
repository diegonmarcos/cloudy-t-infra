# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/scripts/cloud-ship-container-step-deploy-compose.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# Step: Run containers on VM via docker compose (standard or custom)
# Sourced by cloud-ship-container-engine.sh — do not execute directly

step_compose() {
    CURRENT_STEP="compose"
    [ -z "$DEPLOY_HOST" ] && { log "No deploy.host -- skipping compose"; return 0; }
    [ -z "$DEPLOY_PATH" ] && { log "ERROR: deploy.remote_path not set in build.json"; return 1; }

    # Ensure Docker daemon is running
    if ! ssh_with_retry "$DEPLOY_HOST" "docker info >/dev/null 2>&1"; then
        log_warn "Docker not running on $DEPLOY_HOST — starting"
        ssh_with_retry "$DEPLOY_HOST" "sudo systemctl start docker" 2>/dev/null || true
        sleep 5
        if ! ssh_with_retry "$DEPLOY_HOST" "docker info >/dev/null 2>&1"; then
            log_error "Docker failed to start on $DEPLOY_HOST"
            return 1
        fi
    fi

    # ── GHCR credentials on the VM ─────────────────────────────────────────
    # Repair first: /root/.docker/config.json may exist as a DIRECTORY due to a
    # historical `docker run -v /root/.docker/config.json:...` bind-mount where
    # the host path was missing — docker auto-creates such paths as
    # directories, and every `sudo docker compose pull` then fails with
    # auth/manifest errors. Idempotent: no-op when it is a file or missing.
    # Use bash -c explicitly: target VMs may use fish/zsh as login shell.
    ssh_with_retry "$DEPLOY_HOST" 'bash -c '"'"'
        if sudo test -d /root/.docker/config.json; then
            echo "[deploy-compose] /root/.docker/config.json is a DIRECTORY — repairing"
            sudo rm -rf /root/.docker/config.json
        fi
        sudo mkdir -p /root/.docker
    '"'" 2>&1 | while IFS= read -r line; do log "$line"; done

    # Which token logs the VM in. Only a LONG-LIVED token may be written into a
    # VM's docker config: whatever lands there is what every later pull on that
    # box (this ship's compose, vm-images-pull-up.sh, a manual `docker pull`)
    # authenticates with.
    #
    #   1. GHCR_PULL_TOKEN  — env, a dedicated read:packages PAT. Preferred.
    #   2. the vault token file, but ONLY if it actually holds a token.
    #
    # Deliberately NOT GITHUB_TOKEN. It is an Actions installation token
    # (ghs_...): it expires when the job ends and ghcr.io refuses it for the
    # private packages linked to their own source repos (kg-store-binaries,
    # session-memory-binaries — see cloud-ship-registry-digest.sh). Writing it
    # into the VM's config would REPLACE a working credential with one that
    # cannot pull those images now and cannot pull anything an hour later.
    #
    # Why the shape check (2026-10-10, runs 38066044682 / 38073435379): the
    # vault's b0-github/api-key_opaque/token was scrubbed from history and now
    # holds the 14-byte placeholder `***REMOVED***`. The old `[ -f ]` test took
    # that as a token, `docker login` failed on every service of every deploy,
    # the failure was a warning, and the deploy user (ubuntu on oci-apps) was
    # left with NO ghcr.io credential — so the first private image that was not
    # already cached locally (kg-store-binaries, after a prune) failed
    # `unauthorized` and the deploy died. The value is never printed: only its
    # shape is tested.
    _ghcr_token_usable() {
        case "$1" in
            *[!A-Za-z0-9_]*|'') return 1 ;;          # placeholder (`*`), whitespace, empty
            ghp_*|github_pat_*|gho_*|ghu_*) [ "${#1}" -ge 36 ] ;;
            *) return 1 ;;                          # ghs_ (ephemeral) and anything else
        esac
    }
    GHCR_TOKEN_VAL=""; _ghcr_src=""
    GHCR_TOKEN_FILE="${HOME}/git/cloud-vault/Shared/Providers/B_SERVICES-CLOUD/b0-github/api-key_opaque/token"
    if _ghcr_token_usable "${GHCR_PULL_TOKEN:-}"; then
        GHCR_TOKEN_VAL="$GHCR_PULL_TOKEN"; _ghcr_src="GHCR_PULL_TOKEN"
    elif [ -n "${GHCR_PULL_TOKEN:-}" ]; then
        log_warn "GHCR_PULL_TOKEN is set but is not a PAT (ghp_/github_pat_) — ignoring it"
    fi
    if [ -z "$GHCR_TOKEN_VAL" ] && [ -f "$GHCR_TOKEN_FILE" ]; then
        _ghcr_file_tok="$(tr -d '[:space:]' < "$GHCR_TOKEN_FILE")"
        if _ghcr_token_usable "$_ghcr_file_tok"; then
            GHCR_TOKEN_VAL="$_ghcr_file_tok"; _ghcr_src="vault token file"
        else
            log_warn "vault GHCR token file holds no usable token (scrubbed placeholder?) — not logging $DEPLOY_HOST in with it"
        fi
        unset _ghcr_file_tok
    fi

    if [ -n "$GHCR_TOKEN_VAL" ]; then
        # Login as root AND as the deploy user. Docker reads registry auth from
        # the CALLING user's ~/.docker/config.json, not the daemon's — and
        # step_compose runs `docker compose pull` WITHOUT sudo.
        #
        # Detached, not ssh_with_retry: `docker login` does a network round-trip
        # to ghcr.io from the VM and takes ~60s on a loaded/distant host; held
        # over one ssh session it dropped with 255 (runs 30756461937 /
        # 30757890274). The token goes over stdin into a umask-077 file rather
        # than into the uploaded payload, which sits on /tmp while it runs.
        _ghcr_tok="/tmp/.ghcr-tok-$$"
        printf '%s\n' "$GHCR_TOKEN_VAL" \
            | ssh $SSH_OPTS "$DEPLOY_HOST" "umask 077; cat > $_ghcr_tok" || true
        if ssh_run_detached "$DEPLOY_HOST" \
               "sudo docker login ghcr.io -u diegonmarcos --password-stdin < $_ghcr_tok >/dev/null 2>&1; _rc=\$?; docker login ghcr.io -u diegonmarcos --password-stdin < $_ghcr_tok >/dev/null 2>&1 || _rc=1; rm -f $_ghcr_tok; exit \$_rc" \
               "ghcr-login-$(basename "$DEPLOY_PATH")"; then
            log "GHCR login OK on $DEPLOY_HOST (token: $_ghcr_src)"
        else
            log_warn "GHCR login on $DEPLOY_HOST with $_ghcr_src failed — falling back to the VM's existing credential"
            ssh $SSH_OPTS "$DEPLOY_HOST" "rm -f $_ghcr_tok" >/dev/null 2>&1 || true
        fi
    else
        log_warn "no long-lived GHCR pull token (set GHCR_PULL_TOKEN: a classic PAT with read:packages only) — using the VM's existing ghcr.io credential"
    fi
    unset GHCR_TOKEN_VAL

    # Make sure the DEPLOY USER can pull, whatever happened above. Its
    # ~/.docker/config.json is the one `docker compose pull` reads. When it has
    # no working ghcr.io entry but root's does, mirror root's entry into it. All
    # VM-local: the credential is read and written on the VM, never crosses the
    # wire, never reaches a log. The deploy user already runs passwordless sudo
    # (every step here uses it), so this widens nobody's access. Validity is
    # tested against api.github.com (200 = live PAT), never printed.
    _ghcr_ensure_payload='set -u
umask 077
_live() { [ -n "$1" ] && [ "$(curl -s -m 20 -o /dev/null -w "%{http_code}" -H "Authorization: Basic $1" https://api.github.com/user)" = 200 ]; }
command -v jq >/dev/null 2>&1 || { echo "[ghcr] jq missing on VM — cannot check the deploy user credential"; exit 0; }
_me=$(id -un)
_u=$(jq -r ".auths[\"ghcr.io\"].auth // empty" "$HOME/.docker/config.json" 2>/dev/null || true)
if _live "$_u"; then echo "[ghcr] $_me: ghcr.io credential OK"; exit 0; fi
_r=$(sudo jq -r ".auths[\"ghcr.io\"].auth // empty" /root/.docker/config.json 2>/dev/null || true)
if ! _live "$_r"; then echo "[ghcr] $_me: NO working ghcr.io credential on this VM (neither $_me nor root) — private images will not pull"; exit 1; fi
mkdir -p "$HOME/.docker"
[ -s "$HOME/.docker/config.json" ] || echo "{}" > "$HOME/.docker/config.json"
jq --arg a "$_r" ".auths[\"ghcr.io\"] = {auth: \$a}" "$HOME/.docker/config.json" > "$HOME/.docker/config.json.tmp" \
  && mv "$HOME/.docker/config.json.tmp" "$HOME/.docker/config.json" && chmod 600 "$HOME/.docker/config.json"
echo "[ghcr] $_me: had no working ghcr.io credential — mirrored root'"'"'s (VM-local)"'
    if ssh_run_detached "$DEPLOY_HOST" "$_ghcr_ensure_payload" "ghcr-ensure-$(basename "$DEPLOY_PATH")"; then
        :
    else
        log_warn "GHCR: $DEPLOY_HOST has no working ghcr.io credential — pulls of PRIVATE ghcr.io images will fail with 'unauthorized' below; public images still work"
    fi
    unset _ghcr_ensure_payload

    # Pre-hook (runs on VM before containers start)
    if [ -n "$COMPOSE_PRE_HOOK" ]; then
        if ssh_with_retry "$DEPLOY_HOST" "grep -q 'entrypoint.*$COMPOSE_PRE_HOOK' $DEPLOY_PATH/$REMOTE_COMPOSE_REL 2>/dev/null"; then
            log "Skipping pre_hook '$COMPOSE_PRE_HOOK' — container entrypoint"
        else
            log "Running pre-hook: $COMPOSE_PRE_HOOK"
            # Detached, not ssh_with_retry: hooks are minute-scale remote work
            # (fetch-mcp-bearer.sh does an OIDC round-trip), and holding one ssh
            # session open for them hits the same transport drop the compose
            # payload hits. chat-mattermost → oci-apps, 2026-08-02: every attempt
            # died at ~60s with exit 255, and each retry re-ran the whole hook
            # from scratch — 4 runs, ~6 min, then the ship failed. Detached keeps
            # the hook running across a dropped poll and returns its REAL rc.
            ssh_run_detached "$DEPLOY_HOST" \
                "cd $DEPLOY_PATH && chmod +x $COMPOSE_PRE_HOOK && ./$COMPOSE_PRE_HOOK" \
                "prehook-$(basename "$DEPLOY_PATH")"
        fi
    fi

    # ── Compose up policy: NEVER build on the deploy VM. ──
    # All images are pre-built by the engine and pushed to GHCR (step_docker).
    # VMs only PULL — they never rebuild. --no-build (ALWAYS set) keeps 1GB
    # e2-micro VMs alive (compose `build` would OOM) and guarantees the running
    # image matches what was tested in CI. `--build` in build.json's
    # deploy.compose_flags is IGNORED; the engine logs a warning below.
    #
    # ── Recreate / pull policy: decoupled ensure-running vs. real redeploy ──
    # step_compose now ALWAYS runs in the ship pipeline — even when nothing
    # changed — so a container stopped out-of-band (load-shedder killing docker,
    # VM reboot) is brought back `up` (gcp-proxy's whole stack sat Exited while
    # two `ship` re-dispatches no-op'd, 2026-06). See the Phase-3 comment in
    # cloud-ship-container-engine.sh. To keep that cheap, pull + recreate are
    # derived from what actually changed:
    #   • --pull always    → only when the image changed ($DOCKER_IMAGE_CHANGED).
    #     The fleet pins :latest tags, so "missing" once let a stale locally
    #     cached image shadow a freshly-pushed GHCR image forever — crawlee's
    #     amd64 mispush (run 27409752538) kept winning over the corrected arm64
    #     build. When the image is UNCHANGED there is nothing new to fetch, so we
    #     use --pull missing (no needless registry hit; local cache authoritative).
    #   • recreate → compose's own verdict. A plain `up -d` recreates the services whose config or image
    #     hash moved, starts the stopped ones and leaves the rest running (no `down`, no --force-recreate:
    #     a changed image in one service, or a redeploy, must not restart its neighbours). What compose cannot
    #     see is the content of a bind-mounted file this ship delivers: those services alone are recreated
    #     (mount_record below), each logged with the reason.
    #
    # DOCKER_IMAGE_CHANGED / CONFIG_CHANGED are set by the ship pipeline. When
    # step_compose is invoked standalone (`build.sh compose`) both are UNSET; we
    # then keep the historical full refresh (pull always + down + force-recreate) so the
    # manual command still forces a clean redeploy.
    if [ -z "${DOCKER_IMAGE_CHANGED+x}" ] && [ -z "${CONFIG_CHANGED+x}" ]; then
        _PULL_POLICY="--pull always"; _RECREATE="--force-recreate"; COMPOSE_PULL_FIRST="true"
    else
        if [ -n "${DOCKER_IMAGE_CHANGED:-}" ]; then
            _PULL_POLICY="--pull always"; COMPOSE_PULL_FIRST="true"
        else
            _PULL_POLICY="--pull missing"; COMPOSE_PULL_FIRST="false"
        fi
        _RECREATE=""
    fi
    # A rendered compose whose mounts cannot be read is refreshed in full, as before.
    local _mounts="" _record="" _forced=""
    if ! _mounts="$(mount_record)"; then
        log_warn "cannot read the bind mounts of $COMPOSE_FILE: recreating the whole stack"
        _RECREATE="--force-recreate"
    elif [ -z "$_RECREATE" ]; then
        _record="$(ssh_with_retry "$DEPLOY_HOST" "cat '$DEPLOY_PATH/.mount-hashes' 2>/dev/null || echo NONE")" || return 1
        [ "$_record" = NONE ] || _forced="$(mount_changed "$_record" "$_mounts" | tr '\n' ' ')"
        [ -z "${_forced// /}" ] || log "recreating ${_forced}: a file it bind-mounts changed, which compose cannot see"
    fi
    COMPOSE_UP_FLAGS="--no-build $_PULL_POLICY $_RECREATE"
    if echo "$COMPOSE_FLAGS" | grep -q -- '--build'; then
        log_warn "deploy.compose_flags contains --build but VM rebuilds are disabled — using --no-build (engine pushes pre-built images to GHCR)"
    fi

    # v1→v2 layout migration cleanup. Older deploys placed docker-compose.yml at
    # the project ROOT; v2 canonical is a subdir (compose/docker-compose.yml). A
    # lingering root file lets `docker compose` (or any `cd $dir && docker
    # compose up`, e.g. the cloud-infra-local MCP tool) start a SECOND compose
    # project that grabs the same explicit `container_name`. The canonical
    # `down --remove-orphans` only evicts its own project, so that foreign
    # container then blocks `up` with "container name already in use" (cloud-mail-mcp,
    # 2026-06-16). When canonical compose lives in a subdir, tear down + delete
    # any stale root file first so deploys stay idempotent. Runs on the VM; no
    # single quotes (embedded into a single-quote-wrapped bash -c PAYLOAD).
    LEGACY_COMPOSE_CLEANUP=""
    case "$REMOTE_COMPOSE_REL" in
        */*) LEGACY_COMPOSE_CLEANUP='if [ -f docker-compose.yml ]; then docker compose -f docker-compose.yml --project-directory . down --remove-orphans 2>/dev/null || true; rm -f docker-compose.yml; fi' ;;
    esac

    # Foreign-project container eviction. Our `down --remove-orphans` runs with
    # project = basename($DEPLOY_PATH) (via --project-directory .), so it ONLY
    # removes containers compose recorded under THAT project. A container created
    # under a DIFFERENT project with the same explicit container_name — e.g. a
    # manual `cd compose && docker compose up` (project="compose") or the
    # cloud-infra MCP devops_docker_compose_up — survives the `down`, then blocks
    # `up` with "container name already in use" (wireguard-mesh + etherpad_postgres,
    # 2026-06-22). Force-remove the declared container_names by hand first:
    # idempotent (no-op when `down` already removed them), data-driven from
    # build.json, and lossless — `docker rm -f` drops only the container, named
    # volumes persist.
    EVICT_NAMED=""
    # declared_container_names (engine) fails loudly on a malformed containers{}
    # instead of returning a silently truncated list — see #20/L3 there. A short
    # list here is not cosmetic: the containers it omits are the ones that never
    # get evicted, so `up` finds them still holding their names.
    # Two statements, not a pipeline: the function's exit status is what must be
    # checked, and in `f | tr` the shell reports tr's status, not f's.
    _cnames="$(declared_container_names "$SERVICE_DIR/build.json")" || return 1
    _cnames="$(printf '%s' "$_cnames" | tr '\n' ' ')"
    # #1886: evict only the names THIS compose recreates. infra-sec_authelia
    # declares postlite-authelia (containers.postlite) but its compose renders
    # only authelia + authelia-redis; infra-db_postlite's compose is the one that
    # creates postlite-authelia. Evicting every declared name removed it on each
    # authelia deploy and `up` never brought it back (Ship 45308011308, Deploy ->
    # gcp-proxy: "liveness: MISSING postlite-authelia"). A declared name the
    # compose does not create is left alone and must already be running; if it
    # is not, FOREIGN_GATE fails the deploy BEFORE `down`, while the old
    # containers still serve. An unparseable compose (no container_name found)
    # keeps the old evict-everything behaviour rather than guessing.
    _composed="$(grep -oE '"?container_name"?[[:space:]]*:[[:space:]]*"?[A-Za-z0-9_.-]+' "$COMPOSE_FILE" 2>/dev/null \
        | sed -E 's/.*:[[:space:]]*"?//' | sort -u | tr '\n' ' ' || true)"
    _evict="$_cnames"; _foreign=""
    if [ -n "$_composed" ]; then
        _evict=""
        for _n in $_cnames; do
            case " $_composed " in *" $_n "*) _evict="$_evict $_n" ;; *) _foreign="$_foreign $_n" ;; esac
        done
    fi
    # #1873 fail-closed cutover: every eviction below PARKS the old container (restart policy
    # off, stopped, renamed <name>.ship-parked, recorded in $DEPLOY_PATH/.ship-parked) instead
    # of `docker rm -f`. It is deleted only after the new deploy passed step_health and
    # step_cutover_gate; any failure before that restores it (cloud-ship-container-step-deploy-cutover.sh).
    [ -n "${_evict// /}" ] && EVICT_NAMED="for c in $_evict; do _ship_park \"\$c\" || true; done"
    FOREIGN_GATE=""
    [ -n "$_foreign" ] && FOREIGN_GATE="for c in$_foreign; do [ \"\$(docker inspect -f {{.State.Running}} \"\$c\" 2>/dev/null)\" = true ] || { echo \"[compose] ERROR: \$c is declared by this service but its compose does not create it, and it is not running: refusing to stop the running containers. Deploy the service whose compose renders \$c first (#1886).\" >&2; exit 1; }; done"

    # EVICT_NAMED only knows the names we declare NOW, so it cannot see the one
    # container that matters after a rename: the predecessor, still running
    # under the OLD name, still holding the host port. `down` misses it too —
    # different project, different name — and `up` then dies with
    #   driver failed programming external connectivity on endpoint
    #   cloud-services-mcp: Bind for 10.0.0.6:3101 failed: port is already
    #   allocated
    # which is what happened to c3-services-mcp → cloud-services-mcp (and
    # mail-mcp, mattermost-mcp) on oci-apps. Renaming a service is supposed to
    # be an identity-only change, so it must not require hand-reaping the old
    # container on the box.
    #
    # A host ip:port in our compose file is OUR declaration of that binding —
    # the fleet gives each service a unique one. Anything else holding it is by
    # definition a stale predecessor, so evict on the binding, not on the name.
    # Scoped tightly: only exact host bindings this compose declares, and never
    # a container we ourselves named. `docker rm -f` drops the container only;
    # named volumes persist.
    # `|| true` is load-bearing, not defensive noise. A service with NO host
    # port bindings is normal (network_mode:host publishes nothing — maddy,
    # google-workspace-mcp, google-personal-mcp, ...), and then `grep` matches
    # nothing and exits 1. Under `set -o pipefail` that makes the whole
    # pipeline — and therefore this assignment — return 1, which `set -e`
    # turns into an immediate abort of the entire compose step.
    #
    # It only reproduces in CI: build.sh sets `-e` but not `pipefail`, while
    # GitHub Actions runs steps under `bash -eo pipefail` and exports
    # SHELLOPTS into child shells. So `build.sh compose` run by hand
    # succeeded while the identical code failed in every Ship run — which is
    # exactly how this hid since 1d43ef313. The symptom gave nothing away:
    # "Step 'compose' failed (exit 1)" logged ~9ms after the previous line,
    # no command having run, nothing reaching the VM.
    # every container of every infra-net_* service: network infrastructure is never evicted by another deploy
    _infra_names=""
    for _ib in "$SERVICE_DIR"/../infra-net_*/build.json; do
        [ -f "$_ib" ] || continue
        _infra_names="$_infra_names $(declared_container_names "$_ib" | tr '\n' ' ')"
    done

    EVICT_PORTS=""
    _hostbinds="$(grep -oE '"[0-9][0-9.]*:[0-9]+:[0-9]+"' "$COMPOSE_FILE" 2>/dev/null \
        | tr -d '"' | sed 's/:[0-9]*$//' | sort -u | tr '\n' ' ' || true)"

    [ -n "$_hostbinds" ] && EVICT_PORTS="for hp in $_hostbinds; do for c in \$(docker ps --format '{{.Names}} {{.Ports}}' | grep -F \"\$hp->\" | cut -d' ' -f1); do case \" $_cnames ${_infra_names:-} \" in *\" \$c \"*) ;; *) echo \"[compose] evicting \$c — it holds \$hp, which this service declares\"; _ship_park \"\$c\" || true ;; esac; done; done"

    # ...and the blind spot in the above: it reads bindings off the RENDERED
    # compose, so a service on network_mode:host declares none and _hostbinds
    # comes back empty — even though the app still binds its port on the VM.
    # c3-services-mcp -> cloud-services-mcp switched to network_mode:host in
    # the same change as the rename, so the predecessor kept 10.0.0.6:3101, the
    # new container died on bind, and health saw an empty `docker compose ps`
    # for 46h. c3-infra-mcp -> cloud-infra-mcp was the second shape: both sides
    # host-networked, the old container holding 10.0.0.6:3100 while
    # `docker ps` showed no ports at all.
    #
    # So for a host-network compose, the VM-side payload asks the kernel who
    # holds .ports.app (ss -> pid -> /proc/<pid>/cgroup -> container), plus
    # `docker ps` for a bridged holder whose socket belongs to docker-proxy.
    # ONLY .ports.app, deliberately: the other keys are container-internal
    # (chat-mattermost declares db:5432, api:8080).
    #
    # AND IT COMPARES THE LISTEN ADDRESS, NOT JUST THE PORT. Two sockets on
    # one port only collide when their addresses overlap: the same address, or
    # either side on a wildcard (0.0.0.0, ::, *). 127.0.0.1:8081 and
    # 10.0.0.6:8081 coexist on Linux. Matching the port alone is how the
    # c3-infra-api deploy on 2026-10-10 21:51 logged
    #   evicting matomo-hybrid — it holds :8081, which this service binds
    # for matomo's internal 127.0.0.1:8081 listener against its own
    # 10.0.0.6:8081, and matomo stayed gone for three days.
    #
    # The deploying service's own address is not declared anywhere (each app
    # reads it from its own env var: HOST, MCP_HTTP_HOST, LISTEN_HOST, ...), so
    # it is OBSERVED: before `down`, the payload records which addresses our
    # own declared containers listen on for .ports.app. Not running (first
    # deploy, an absent service, a rename) means unknown, and unknown is
    # treated as 0.0.0.0 — overlaps everything, which is exactly the old
    # port-only behaviour, so the rename cases above are still evicted.
    #
    # The VM-side logic lives in evict_socket_lib (below step_compose) so
    # 9_others/test/test_compose_evict_socket_address.sh runs the very text the
    # payload carries against stubbed ss/docker.
    EVICT_SOCKET_PRE=""
    EVICT_SOCKET=""
    if grep -q '"network_mode":"host"' "$COMPOSE_FILE" 2>/dev/null; then
        # #1873: the port the rendered compose actually binds, not build.json .ports.app blindly (see
        # compose_bound_app_port below; .ports.app stays the fallback and the on/off switch).
        _appport="$(compose_bound_app_port "$COMPOSE_FILE" "$SERVICE_DIR/build.json")"
        case "$_appport" in
            ''|*[!0-9]*) ;;
            *) EVICT_SOCKET_PRE="$(evict_socket_pre "$_appport" "$_cnames" "$_infra_names")"
               EVICT_SOCKET="$(evict_socket_run "$_appport")" ;;
        esac
    fi

    # #1873: after the evictions, refuse to `up` when a container could not be parked (it was
    # restarted in place instead); the engine then restores whatever was parked (fail closed).
    SHIP_PARK_GATE="$(ship_park_gate)"

    # #2365: wait for the runs in flight before `down`, re-run the idempotent ones after `up`.
    RUN_HOLD_PRE=""; RUN_HOLD_POST=""
    if command -v run_hold_lines >/dev/null 2>&1; then run_hold_lines || return 1
    elif [ -n "$(get_config deploy.run_hold.container)" ]; then log_error "deploy.run_hold declared but its step file is not sourced"; return 1; fi

    # #2420: a service that declares deploy.hitless is never taken down while it runs
    # (cloud-ship-container-step-deploy-hitless.sh); only a stack that is not running takes the paths below.
    _hitless_done=""
    if [ -n "$(get_config deploy.hitless.container)" ]; then
        command -v step_compose_hitless >/dev/null 2>&1 || { log_error "deploy.hitless declared but its step file is not sourced: refusing a redeploy with a gap"; return 1; }
        _hl_rc=0; step_compose_hitless || _hl_rc=$?
        case "$_hl_rc" in 0) _hitless_done=1 ;; 10) ;; *) return 1 ;; esac
    fi

    if [ -n "$_hitless_done" ]; then
        :
    elif [ "$COMPOSE_CUSTOM" = "true" ]; then
        # ── Custom compose script: self-contained, used by both ship + container-init ──
        # Generated in a tmpdir (ship transient — never pollutes dist/ or git working tree).
        SCRIPT_NAME="build-step-compose-custom.sh"
        TMP_SCRIPT="$(mktemp -t compose-custom.XXXXXX.sh)"
        # Cleanup rides the engine's EXIT handler (_engine_on_exit). A `trap ... EXIT` here replaced
        # that handler, and with it the #1873 cutover restore and the failed-step log line.
        _ENGINE_TMP_FILES="$TMP_SCRIPT"
        log "Generating $SCRIPT_NAME (flags: $COMPOSE_UP_FLAGS)"
        {
            cat <<'COMPOSE_HEADER'
#!/bin/sh
set -e
if ! docker info >/dev/null 2>&1; then
  echo "[compose-custom] Docker not running — starting..."
  sudo systemctl start docker 2>/dev/null || true
  sleep 5
  docker info >/dev/null 2>&1 || { echo "[compose-custom] ERROR: Docker failed to start" >&2; exit 1; }
fi
# v2 layout: secrets live at compose/.secrets (alongside docker-compose.yml).
# But --project-directory . forces docker-compose's env_file resolution to
# ./.secrets at project root. Symlink so env_file: [".secrets"] in the YAML
# AND --env-file CLI both resolve to the same file.
ENV_FILE_FLAG=""
if [ -f compose/.secrets ]; then
  [ -e .secrets ] || ln -sf compose/.secrets .secrets
  ENV_FILE_FLAG="--env-file .secrets"
elif [ -f .secrets ]; then
  ENV_FILE_FLAG="--env-file .secrets"
fi
COMPOSE_HEADER
            # v2: compose at compose/ subdir; force project-dir=CWD for env_file/volumes resolution
            echo "COMPOSE_FILE_FLAG='-f $REMOTE_COMPOSE_REL --project-directory .'"
            [ -n "$LEGACY_COMPOSE_CLEANUP" ] && echo "$LEGACY_COMPOSE_CLEANUP"
            # Pull-gate: when refreshing to a new image, OBTAIN it BEFORE tearing
            # down the running container. A pull that fails (private/denied GHCR,
            # registry down) must NOT proceed to `down` unless the image is
            # already cached locally — otherwise a healthy container is destroyed
            # for an image we can't start (dagu outage 2026-07-11: private
            # dagu-binaries → pull denied → down → up couldn't pull → no
            # container). Since the gate pulls explicitly, `up` uses --pull
            # missing (below) so the cache-fallback path doesn't re-trigger the
            # failing pull.
            if [ "$COMPOSE_PULL_FIRST" = "true" ]; then
                cat <<'PULL_GATE'
if ! docker compose $COMPOSE_FILE_FLAG $ENV_FILE_FLAG pull; then
  echo "[compose-custom] pull failed — verifying local image cache before teardown" >&2
  _miss=0
  for _img in $(docker compose $COMPOSE_FILE_FLAG $ENV_FILE_FLAG config --images 2>/dev/null); do
    docker image inspect "$_img" >/dev/null 2>&1 || { echo "[compose-custom] ERROR: $_img neither pullable nor cached locally" >&2; _miss=1; }
  done
  [ "$_miss" = 0 ] || { echo "[compose-custom] ERROR: refusing to tear down running container(s) for an unobtainable image" >&2; exit 1; }
  echo "[compose-custom] images present locally — proceeding with cache" >&2
fi
PULL_GATE
            fi
            # #1873: the park helper every eviction below calls.
            ship_park_lib
            ship_up_lib
            echo "_ship_stack_lock"
            # #2365: wait for the runs in flight first; what follows stays right before `down`.
            [ -n "$RUN_HOLD_PRE" ] && printf '%s\n' "$RUN_HOLD_PRE"
            # #1886: a declared container this compose does not create must be live before `down`.
            [ -n "$FOREIGN_GATE" ] && printf '%s\n' "$FOREIGN_GATE"
            # Before `down`: record which addresses our own containers listen on.
            [ -n "$EVICT_SOCKET_PRE" ] && printf '%s\n' "$EVICT_SOCKET_PRE"
            if [ -n "$_RECREATE" ]; then
                echo 'docker compose $COMPOSE_FILE_FLAG $ENV_FILE_FLAG down --remove-orphans 2>/dev/null || true'
            else
                echo '_SP_PROJECT="$(docker compose $COMPOSE_FILE_FLAG $ENV_FILE_FLAG config 2>/dev/null | sed -n "s/^name: //p" | head -1)"'
            fi
            [ -n "$EVICT_NAMED" ] && echo "$EVICT_NAMED"
            [ -n "$EVICT_PORTS" ] && echo "$EVICT_PORTS"
            [ -n "$EVICT_SOCKET" ] && echo "$EVICT_SOCKET"
            echo "$SHIP_PARK_GATE"
            # Gate already pulled → up must not re-pull (would re-hit the failure
            # on the cache-fallback path). Swap always→missing for the up line.
            _CUSTOM_UP_FLAGS="$COMPOSE_UP_FLAGS"
            [ "$COMPOSE_PULL_FIRST" = "true" ] && _CUSTOM_UP_FLAGS="${COMPOSE_UP_FLAGS/--pull always/--pull missing}"
            if [ -n "$_RECREATE" ]; then
                echo "_dc_retry docker compose \$COMPOSE_FILE_FLAG \$ENV_FILE_FLAG up -d $_CUSTOM_UP_FLAGS"
            else
                echo "_ship_up \"$_forced\" \"docker compose \$COMPOSE_FILE_FLAG \$ENV_FILE_FLAG\" $_CUSTOM_UP_FLAGS"
            fi
            [ -n "$RUN_HOLD_POST" ] && printf '%s\n' "$RUN_HOLD_POST"
        } > "$TMP_SCRIPT"
        chmod +x "$TMP_SCRIPT"

        log "Deploying + running $SCRIPT_NAME on $DEPLOY_HOST"
        rsync -az "$TMP_SCRIPT" "$DEPLOY_HOST:$DEPLOY_PATH/$SCRIPT_NAME"
        # Same reasoning as the standard path below — this custom script also
        # pulls images, so it must not hold a single ssh session open either.
        # compose_run, not ssh_run_detached: a service that declares deploy.drain must not be
        # recreated under live agents (cloud-ship-container-step-deploy-drain.sh).
        compose_run \
            "cd $DEPLOY_PATH && sh $SCRIPT_NAME; _rc=\$?; rm -f $SCRIPT_NAME; exit \$_rc" \
            "compose-custom-$(basename "$DEPLOY_PATH")" "$_cnames"
        rm -f "$TMP_SCRIPT"
        _ENGINE_TMP_FILES=""
    else
        # ── Standard: direct docker compose up ──
        # v2 layout: prefer compose/.secrets; fall back to ./.secrets. The flag
        # is resolved by the REMOTE shell, so the whole command MUST run under
        # bash — target VMs use fish as the login shell (e.g. oci-apps), and
        # fish rejects POSIX `$(...)` command substitution ("command
        # substitutions not allowed here"), silently dropping --env-file.
        # Without --env-file docker compose has NO interpolation source, so any
        # `${SECRET}` referenced inside an `environment:` value (e.g. a
        # DATABASE_URL embedding ${POSTGRES_PASSWORD}) renders EMPTY while
        # `env_file:` values still resolve via --project-directory — a silent,
        # asymmetric secret corruption (paca-api SASL auth failure, 2026-06-14).
        # Wrap in `bash -c` for guaranteed POSIX semantics — same pattern as the
        # GHCR-repair block above. PAYLOAD is built with double quotes only (no
        # single quotes) so it can be single-quote-wrapped for fish→bash verbatim.
        CF="-f $REMOTE_COMPOSE_REL --project-directory ."
        # #1873: the park helper (multi-line text, defined before any eviction) and its gate.
        SHIP_PARK_DEF="$(ship_park_lib; ship_up_lib)"
        ENV_FILE_PROBE='ENV_FILE_FLAG="$([ -f compose/.secrets ] && echo --env-file compose/.secrets || { [ -f .secrets ] && echo --env-file .secrets; })"'
        # #1686: a service moved to Cloud Run keeps its compose under `profiles: [cloud-run]` (Rule 16: the
        # declaration stays). With every service profile-gated, `up` fails "no service selected" AFTER `down`
        # has already removed the running containers, which took cloudy-browser-headless and scrappers-api
        # off oci-apps on 2026-11-18 03:16 before their Cloud Run path was live. When the resolved project
        # selects no service, the stack is served elsewhere: change nothing on the VM and succeed. A compose
        # file that does not resolve at all (config exits non-zero) is NOT this case and goes on to fail loudly.
        GATED_PROBE='_svcs="$(docker compose '"$CF"' $ENV_FILE_FLAG config --services 2>/dev/null)"; _crc=$?; if [ "$_crc" -eq 0 ] && [ -z "$_svcs" ]; then echo "compose: every service is profile-gated (served elsewhere, e.g. Cloud Run); nothing started or stopped on this VM"; exit 0; fi'
        log "Running docker compose up on $DEPLOY_HOST:$DEPLOY_PATH (compose=$REMOTE_COMPOSE_REL)"
        # #2184: a planned recreate must not page. tier1-watchdog (tier1-apps.nix)
        # stays silent while its hold file is younger than tier1_hold_max_secs
        # (default 600 = the 10-minute deploy grace), so the deploy touches it
        # before `down` and lets it expire by itself. Best effort: a VM without
        # passwordless sudo just relies on the watchdog's own 4-check grace.
        TIER1_HOLD_TOUCH="{ sudo -n touch /run/tier1-watchdog.hold 2>/dev/null || true; }"
        # Scoped: no `down`; evictions then only touch containers of OTHER projects (_SP_PROJECT).
        _DC="docker compose $CF \$ENV_FILE_FLAG"
        _STD_UP_FLAGS="$COMPOSE_UP_FLAGS"
        [ "$COMPOSE_PULL_FIRST" = "true" ] && _STD_UP_FLAGS="${COMPOSE_UP_FLAGS/--pull always/--pull missing}"
        if [ -n "$_RECREATE" ]; then
            _DOWN="$_DC down --remove-orphans 2>/dev/null"
            _UP="_dc_retry $_DC up -d $_STD_UP_FLAGS"
        else
            _DOWN="_SP_PROJECT=\"\$($_DC config 2>/dev/null | sed -n \"s/^name: //p\" | head -1)\""
            _UP="_ship_up \"$_forced\" \"$_DC\" $_STD_UP_FLAGS"
        fi
        if [ "$COMPOSE_PULL_FIRST" = "true" ]; then
            # Pull-gate: obtain the new image BEFORE `down`. On pull failure,
            # proceed only if every image is already cached locally; otherwise
            # abort BEFORE teardown (never destroy a running container for an
            # image we can't start — dagu outage 2026-07-11). Gate pulls
            # explicitly → `up` uses --pull missing so the cache-fallback path
            # doesn't re-hit the failing pull.
            PULL_GATE="docker compose $CF \$ENV_FILE_FLAG pull || { for _img in \$(docker compose $CF \$ENV_FILE_FLAG config --images 2>/dev/null); do docker image inspect \"\$_img\" >/dev/null 2>&1 || { echo \"ERROR: \$_img neither pullable nor cached — refusing teardown\" >&2; exit 1; }; done; }"
            PAYLOAD="cd \"$DEPLOY_PATH\" && $ENV_FILE_PROBE; $GATED_PROBE; $SHIP_PARK_DEF
_ship_stack_lock
$TIER1_HOLD_TOUCH; ${FOREIGN_GATE:+$FOREIGN_GATE; }${LEGACY_COMPOSE_CLEANUP:+$LEGACY_COMPOSE_CLEANUP; }$PULL_GATE; ${RUN_HOLD_PRE:+$RUN_HOLD_PRE; $TIER1_HOLD_TOUCH; }${EVICT_SOCKET_PRE:+$EVICT_SOCKET_PRE; }$_DOWN; ${EVICT_NAMED:+$EVICT_NAMED; }${EVICT_PORTS:+$EVICT_PORTS; }${EVICT_SOCKET:+$EVICT_SOCKET; }$SHIP_PARK_GATE; $_UP${RUN_HOLD_POST:+ && { $RUN_HOLD_POST; \}}"
        else
            PAYLOAD="cd \"$DEPLOY_PATH\" && $ENV_FILE_PROBE; $GATED_PROBE; $SHIP_PARK_DEF
_ship_stack_lock
$TIER1_HOLD_TOUCH; ${FOREIGN_GATE:+$FOREIGN_GATE; }${LEGACY_COMPOSE_CLEANUP:+$LEGACY_COMPOSE_CLEANUP; }${RUN_HOLD_PRE:+$RUN_HOLD_PRE; $TIER1_HOLD_TOUCH; }${EVICT_SOCKET_PRE:+$EVICT_SOCKET_PRE; }$_DOWN; ${EVICT_NAMED:+$EVICT_NAMED; }${EVICT_PORTS:+$EVICT_PORTS; }${EVICT_SOCKET:+$EVICT_SOCKET; }$SHIP_PARK_GATE; $_UP${RUN_HOLD_POST:+ && { $RUN_HOLD_POST; \}}"
        fi
        # Detached + poll, NOT one long-held ssh: the pull/extract can run for
        # minutes with an almost-idle ssh channel, which is exactly when the
        # wg path to the CI runner lapses and drops the stream (exit 255).
        # See ssh_run_detached in cloud-ship-container-engine.sh.
        # compose_run = ssh_run_detached, behind the agent drain when deploy.drain is declared.
        compose_run "$PAYLOAD" "compose-$(basename "$DEPLOY_PATH")" "$_cnames"
    fi

    stop_on_demand_containers || return 1

    # ── Post-hook, with a REVISION-SCOPED run receipt ──────────────────
    # The hook is the only thing that turns freshly-synced config into live
    # state (stalwart's activate.sh creates the mail accounts). Before this
    # receipt existed there was NO durable evidence on the VM that it ever
    # ran for the revision just synced: ssh_run_detached DELETES its remote
    # /tmp log on success, so a green ship left nothing behind, and the only
    # log an operator could find was a LEFTOVER one from an earlier run that
    # never finished. On 2026-09-04 the fixed activate.sh sat on oci-mail
    # with mtime 23:11 while the newest post-hook log was 19:33 — four hours
    # stale — and four declared mail accounts did not exist for a day, with
    # the MX happily accepting their mail.
    #
    # Existence is NOT the check. A stale artifact satisfies "a log exists",
    # which is exactly the trap. The receipt is a token unique to THIS ship
    # (revision + epoch + pid), written by the remote payload only after the
    # hook exits 0, into a path the payload wipes first. So the file can only
    # hold this token if this run's hook actually ran to completion, and any
    # older receipt is a hard mismatch rather than a pass.
    #
    # The revision is the deployed service tree's own sha (a_solutions is a
    # submodule — that is the sha which defines the hook's contents), with
    # GITHUB_SHA as the fallback for a stripped checkout.
    if [ -n "$COMPOSE_POST_HOOK" ]; then
        _ph_rev="$(git -C "${SERVICE_DIR:-.}" rev-parse --short=12 HEAD 2>/dev/null || true)"
        [ -n "$_ph_rev" ] || _ph_rev="${GITHUB_SHA:-norev}"
        _ph_token="${_ph_rev}.$(date +%s).$$"
        _ph_receipt="$DEPLOY_PATH/.posthook-receipt"
        log "Running post-hook: $COMPOSE_POST_HOOK (receipt $_ph_token)"
        ssh_run_detached "$DEPLOY_HOST" \
            "cd $DEPLOY_PATH && rm -f '$_ph_receipt' && chmod +x $COMPOSE_POST_HOOK && SHIP_REVISION='$_ph_rev' ./$COMPOSE_POST_HOOK && printf '%s\n' '$_ph_token' > '$_ph_receipt'" \
            "posthook-$(basename "$DEPLOY_PATH")"
        _ph_seen="$(ssh $SSH_OPTS "$DEPLOY_HOST" "cat '$_ph_receipt' 2>/dev/null" 2>/dev/null | tr -d ' \r\n' || true)"
        if [ "$_ph_seen" != "$_ph_token" ]; then
            log_error "post-hook receipt MISMATCH on $DEPLOY_HOST:$_ph_receipt"
            log_error "  expected: $_ph_token"
            log_error "  found:    ${_ph_seen:-<absent>}"
            log_error "  → $COMPOSE_POST_HOOK did not run to completion for revision $_ph_rev; the synced config is NOT active."
            return 1
        fi
        log "Post-hook receipt verified for revision $_ph_rev"
    fi

    # Verify — a gate, not a log line (#560). This used to print `docker ps`
    # filtered by name and return 0 whatever it said, so a deploy could END
    # with a container in `created` and still exit green. Compose completes
    # `up` for every declared container or this step goes red.
    log "Verifying declared containers are live..."
    sleep 3
    assert_declared_containers_live || return 1
    # Only a deploy that got this far moves the record, so a failed one forces the same services again.
    if [ -n "$_mounts" ] || [ -n "$_record" ]; then write_mount_record "$_mounts" || return 1; fi
    log "Done."
}

# ── Bind-mounted files: the one change compose cannot see ──────────
# mount_record prints "<service>\t<path on the VM>\t<sha256>" for every file this ship delivers (dist/ and
# deploy.host_sync) that a service of the rendered compose bind-mounts, alone or through a directory inside
# the delivery root. A directory above it (idle-waker reads all of /opt/containers) or data the service
# writes there is not delivered config and never forces a recreate.
mount_record() {
    local refs
    [ -s "$COMPOSE_FILE" ] || return 1
    refs="$(grep -v '^#' "$COMPOSE_FILE" | jq -r --arg root "$DEPLOY_PATH" '. as $c | .services | to_entries[] | .key as $s
        | ((.value.volumes[]? | if type == "string" then split(":")[0] else select(.type == "bind") | .source end),
           (.value.secrets[]? | $c.secrets[if type == "string" then . else .source end].file // empty),
           (.value.configs[]? | $c.configs[if type == "string" then . else .source end].file // empty))
        | select(test("^[./]")) | sub("^\\.(/|$)"; $root + "/") | sub("/+$"; "") | "\($s)\t\(.)"')" || return 1
    # shipped file: <path on the VM> <local file> <delivery root>
    {
        (cd "$DIST_DIR" && find . -type f) | awk -v r="$DEPLOY_PATH" -v d="$DIST_DIR" '{ sub(/^\.\//, ""); print r "/" $0 "\t" d "/" $0 "\t" r }'
        if [ -n "${CONFIG:-}" ] && command -v host_sync_entries >/dev/null 2>&1; then
            host_sync_entries | while IFS="$(printf '\t')" read -r _ from to files; do
                for f in $files; do printf '%s\t%s\t%s\n' "$to/$f" "${VAULT_DIR:-$HOME/git/cloud-vault}/$from/$f" "$to"; done
            done
        fi
    } | awk -F'\t' -v refs="$refs" '
        BEGIN { n = split(refs, line, "\n") }
        { for (i = 1; i <= n; i++) { split(line[i], r, "\t")
              if ($1 == r[2] || (index($1, r[2] "/") == 1 && index(r[2] "/", $3 "/") == 1)) print r[1] "\t" $1 "\t" $2 } }' \
      | while IFS="$(printf '\t')" read -r s p f; do printf '%s\t%s\t%s\n' "$s" "$p" "$(sha256sum < "$f" | cut -d' ' -f1)"; done \
      | LC_ALL=C sort -u
}
# mount_changed <recorded> <current>: the services still declared whose mounted files differ.
mount_changed() {
    LC_ALL=C comm -3 <(printf '%s\n' "$1" | LC_ALL=C sort) <(printf '%s\n' "$2" | LC_ALL=C sort) \
        | sed 's/^\t//' | cut -f1 | sort -u \
        | grep -Fxf <(grep -v '^#' "$COMPOSE_FILE" | jq -r '.services | keys[]') || true
}
write_mount_record() {
    printf '%s\n' "$1" | ssh $SSH_OPTS "$DEPLOY_HOST" "umask 077; cat > '$DEPLOY_PATH/.mount-hashes'" \
        || { log_error "could not write $DEPLOY_PATH/.mount-hashes on $DEPLOY_HOST"; return 1; }
}
# No record yet (first ship with this engine): record what the VM holds BEFORE the rsync overwrites it.
seed_mount_record() {
    local cur vm
    ssh_with_retry "$DEPLOY_HOST" "test -f '$DEPLOY_PATH/.mount-hashes'" >/dev/null 2>&1 && return 0
    cur="$(mount_record)" || return 0
    [ -n "$cur" ] || return 0
    vm="$(ssh_with_retry "$DEPLOY_HOST" "sudo sha256sum -- $(printf '%s\n' "$cur" | cut -f2 | sort -u | sed "s/.*/'&'/" | tr '\n' ' ') 2>/dev/null; true")" || return 1
    write_mount_record "$(printf '%s\n' "$cur" | awk -F'\t' -v vm="$vm" '
        BEGIN { n = split(vm, l, "\n"); for (i = 1; i <= n; i++) h[substr(l[i], 67)] = substr(l[i], 1, 64) }
        { print $1 "\t" $2 "\t" ($2 in h ? h[$2] : "absent") }')"
}
# VM side of the scoped `up`: compose recreates what it sees changed; a forced service it left in place is
# then recreated alone.
ship_up_lib() {
    cat <<'SHIP_UP_LIB'
# #2304: one compose at a time on this stack. A detached payload outlives a cancelled job, so the job lock alone
# does not cover it.
_ship_stack_lock() {
  command -v flock >/dev/null 2>&1 || return 0
  exec 9>"${SHIP_LOCK_DIR:-/tmp}/ship-compose-$(basename "$PWD").lock"
  # only -n: busybox flock (first on PATH on oci-apps) has no -w
  _sl_w=0
  until flock -n 9; do
    [ "$_sl_w" -lt "${SHIP_STACK_WAIT:-600}" ] || { echo "[compose] ERROR: another deploy of this stack still holds it" >&2; exit 1; }
    sleep 5; _sl_w=$((_sl_w+5))
  done
}
# #2304: docker refuses a recreate while a removal of the old container is still running. Wait for that
# removal to finish, then run the same command again (3 attempts in all).
_dc_retry() {
  _dr_f=$(mktemp) || return 1; _dr_n=1
  while :; do
    { _dr_c=0; "$@" 2>&1 || _dr_c=$?; echo "$_dr_c" > "$_dr_f.rc"; } | tee "$_dr_f"
    _dr_rc=$(cat "$_dr_f.rc" 2>/dev/null || echo 1)
    [ "$_dr_rc" = 0 ] && break
    _dr_id=$(grep -oE "removal of container [0-9a-f]+ is already in progress" "$_dr_f" | head -1 | cut -d" " -f4)
    [ -n "$_dr_id" ] && [ "$_dr_n" -lt 3 ] || break
    _dr_n=$((_dr_n+1)); _dr_w=0
    echo "[compose] a removal of container $_dr_id is in progress: waiting for it, then attempt $_dr_n of 3"
    while docker inspect --format "{{.Id}}" "$_dr_id" >/dev/null 2>&1; do
      [ "$_dr_w" -lt 60 ] || break
      _dr_w=$((_dr_w+1)); sleep "${SHIP_RETRY_SLEEP:-2}"
    done
  done
  rm -f "$_dr_f" "$_dr_f.rc"
  return "$_dr_rc"
}
_ship_up() {
  _su_f=$1; _su_dc=$2; shift 2; _su_b=""
  for _su_s in $_su_f; do _su_b="$_su_b $_su_s=$($_su_dc ps -aq $_su_s 2>/dev/null | tr '\n' ',')"; done
  _dc_retry $_su_dc up -d --remove-orphans "$@" || return 1
  for _su_s in $_su_f; do
    _su_id=$($_su_dc ps -aq $_su_s 2>/dev/null | tr '\n' ',')
    case "$_su_b " in
      *" $_su_s=$_su_id "*) echo "[compose] recreating $_su_s: a file it bind-mounts changed, which compose cannot see"
        _dc_retry $_su_dc up -d --no-deps --no-build --pull never --force-recreate $_su_s || return 1 ;;
    esac
  done
}
SHIP_UP_LIB
}

# ── On-demand containers stay stopped (#2133) ────────────────────────
# build.json containers.<role>.on_demand: true = stopped by default, started by its front on a request. `compose up`
# starts every service, so a deploy left the embeddings model (several GB, 2 cores) running for no request.
on_demand_containers() {
    jq -r '(.containers // {}) | to_entries[] | .value | select(type == "object" and .on_demand == true) | .container_name // empty' "$1"
}
stop_on_demand_containers() {
    local od
    od="$(on_demand_containers "$SERVICE_DIR/build.json" | tr '\n' ' ')"
    [ -n "${od// /}" ] || return 0
    log "Stopping on-demand container(s) after up (their front starts them on a request): $od"
    ssh_with_retry "$DEPLOY_HOST" "docker stop $od >/dev/null" || { log_error "could not stop on-demand container(s) $od on $DEPLOY_HOST"; return 1; }
}

# ── Address-aware socket eviction: the VM-side text ─────────────────────────
# Emitted into the compose payload by step_compose for a network_mode:host
# service. POSIX sh on purpose: the custom-compose path runs it under `sh`
# with `set -e`, the standard path under bash. Every loop ends in `:` and every
# call site carries `|| true`, so a "no match" can never abort the deploy.
#
#   evict_socket_pre <port> <declared container names> [protected infra container names]
#       defines the helpers, then records in $_es_own the addresses OUR
#       declared containers listen on for <port>. Runs BEFORE `down`.
#   evict_socket_run <port>
#       evicts every other container whose listener on <port> overlaps an
#       address in $_es_own (unknown = 0.0.0.0, which overlaps everything).
#
# Overlap: the same address, or either side a wildcard (0.0.0.0, ::, *).
# 127.0.0.1, ::1 and 10.0.0.6 are distinct and never collide with each other.
# A v4-mapped v6 address (::ffff:10.0.0.6) is compared as its v4 form. An IPv4 bind, 0.0.0.0 included, never
# overlaps a specific IPv6 address (the mesh front's [fd0c:..]:port); only `::` (dual-stack) does. Containers of
# infra-net_* services are never evicted (run 51177102254 deleted the fleet's IPv6 front).
evict_socket_lib() {
    cat <<'EVICT_SOCKET_LIB'
_es_norm() { _es_a=${1%:*}; _es_a=${_es_a#\[}; _es_a=${_es_a%\]}; _es_a=${_es_a%%\%*}; _es_a=${_es_a#::ffff:}; [ "$_es_a" = "*" ] && _es_a=::; printf '%s\n' "$_es_a"; }
_es_wild() { case "$1" in 0.0.0.0|::|'') return 0 ;; esac; return 1; }
_es_v6() { case "$1" in ::) return 1 ;; *:*) return 0 ;; esac; return 1; }
_es_overlap() { [ "$1" = "$2" ] && return 0; if [ "$1" = 0.0.0.0 ] && _es_v6 "$2"; then return 1; fi; if [ "$2" = 0.0.0.0 ] && _es_v6 "$1"; then return 1; fi; _es_wild "$1" && return 0; _es_wild "$2"; }
_es_mine() { case " $_es_cnames " in *" $1 "*) return 0 ;; esac; return 1; }
_es_protected() { case "$1" in mesh-v6-shim|mesh-v6-shim-*) return 0 ;; esac; case " ${_es_infra:-} " in *" $1 "*) return 0 ;; esac; return 1; }
_es_cid() { sudo sed -nE 's#.*[-/]([0-9a-f]{64})(\.scope)?$#\1#p' "/proc/$1/cgroup" 2>/dev/null | head -1; }
_es_name() { docker inspect --format '{{.Name}}' "$1" 2>/dev/null | sed 's#^/##'; }
_es_listeners() { sudo ss -lntpH "sport = :$1" 2>/dev/null | while read -r _es_st _es_rq _es_sq _es_loc _es_peer _es_proc; do _es_addr=$(_es_norm "$_es_loc"); for _es_p in $(printf '%s\n' "$_es_proc" | grep -oE 'pid=[0-9]+' | cut -d= -f2 | sort -u); do printf '%s %s\n' "$_es_addr" "$_es_p"; done; :; done; }
_es_own_binds() { _es_listeners "$1" | while read -r _es_addr _es_p; do _es_c=$(_es_cid "$_es_p"); [ -n "$_es_c" ] || continue; _es_n=$(_es_name "$_es_c"); [ -n "$_es_n" ] || continue; if _es_mine "$_es_n"; then printf '%s\n' "$_es_addr"; fi; :; done | sort -u | tr '\n' ' '; }
_es_decide() { if _es_protected "$1"; then echo "[compose] keeping $1 — network infrastructure is never evicted (it holds $3:$4)"; return 0; fi; for _es_b in $5; do if _es_overlap "$_es_b" "$3"; then echo "[compose] evicting $1 — it holds $3:$4, which overlaps this service's bind $_es_b:$4"; _ship_park "$2" || true; return 0; fi; done; echo "[compose] keeping $1 — it holds $3:$4, which does not overlap this service's bind ($5) on :$4"; }
_es_evict() { _es_bind=${2:-0.0.0.0}; _es_listeners "$1" | while read -r _es_addr _es_p; do _es_c=$(_es_cid "$_es_p"); [ -n "$_es_c" ] || continue; _es_n=$(_es_name "$_es_c"); [ -n "$_es_n" ] || continue; if ! _es_mine "$_es_n"; then _es_decide "$_es_n" "$_es_c" "$_es_addr" "$1" "$_es_bind"; fi; :; done; docker ps --format '{{.Names}} {{.Ports}}' 2>/dev/null | while read -r _es_n _es_ports; do if ! _es_mine "$_es_n"; then for _es_pp in $(printf '%s\n' "$_es_ports" | tr ',' ' '); do case "$_es_pp" in *":$1->"*) _es_decide "$_es_n" "$_es_n" "$(_es_norm "${_es_pp%%->*}")" "$1" "$_es_bind"; break ;; esac; done; fi; :; done; }
EVICT_SOCKET_LIB
}

evict_socket_pre() {
    evict_socket_lib
    printf '_es_cnames="%s"\n' "$2"
    printf '_es_infra="%s"\n' "${3:-}"
    printf '_es_own=$(_es_own_binds %s) || _es_own=""\n' "$1"
    printf 'echo "[compose] :%s is bound by this service on: ${_es_own:-nothing running — treated as 0.0.0.0}"\n' "$1"
}

evict_socket_run() {
    printf '_es_evict %s "$_es_own" || true\n' "$1"
}

# ── Which port does a host-network compose really bind? (#1873) ─────────────
# compose_bound_app_port <rendered compose file> <build.json>
# Socket eviction used to key on build.json .ports.app alone. On 2026-12-09 08:19Z
# (Ship 48255805954) the Node c3bot-relay was redeployed as a standby on :3139
# (compose env PORT=3139) while its build.json kept .ports.app 3119 for the Caddy
# route; its deploy evicted the Go relay that had just taken 10.0.0.6:3119, and
# nothing served :3119 for ~35 minutes. A standby on another port must never evict
# the live listener. The bind is read from the host-network services of the
# rendered compose: environment.PORT and any `<addr>:<port>` command argument
# (`-listen 10.0.0.6:3119`, gunicorn `--bind 10.0.0.1:4182`). Exactly one distinct
# port there wins; none, several, or no .ports.app in build.json fall back to the
# old behaviour (.ports.app, or empty = no socket eviction).
compose_bound_app_port() {
    _cb_app="$(jq -r '.ports.app // empty' "$2" 2>/dev/null)"
    case "$_cb_app" in ''|*[!0-9]*) return 0 ;; esac
    _cb_ports="$(grep -v '^#' "$1" 2>/dev/null | jq -r '.services[]? | select(.network_mode == "host")
        | ((.environment.PORT? // empty | tostring),
           ((.command // []) | if type == "array" then .[] else empty end | tostring
              | select(test("^[0-9a-fA-F.:\\[\\]]*:[0-9]+$")) | sub(".*:"; "")))' 2>/dev/null \
        | grep -E '^[0-9]+$' | sort -u || true)"
    if [ "$(printf '%s\n' "$_cb_ports" | grep -c .)" = 1 ]; then printf '%s\n' "$_cb_ports"; else printf '%s\n' "$_cb_app"; fi
}

# ── Fail-closed eviction: park, never delete (#1873) ────────────────────────
# ship_park_lib emits the VM-side POSIX text of `_ship_park <container id|name>`, which every
# eviction in the compose payload calls instead of `docker rm -f`. The old container is kept
# restorable: restart policy set to `no` (so a docker daemon restart cannot bring it back onto
# the port), stopped, renamed <name>.ship-parked, and recorded as `<name>|<restart policy>|<was
# running>` in the ledger $_SP_LEDGER (default .ship-parked in $DEPLOY_PATH, the payload's cwd).
# A container that cannot be renamed is put back as it was (policy + started again) and
# .ship-park-failed is written, which ship_park_gate turns into a refusal to `up`.
# The ledger is settled by the engine (cloud-ship-container-step-deploy-cutover.sh):
#   step_cutover_gate  new container owns the real bound port and passes the declared probe
#                      -> parked containers deleted, ledger removed
#   cutover_restore    any failure while armed (compose, post-hook, health, gate) -> the new
#                      containers go down and every parked container is renamed back,
#                      its restart policy restored and, if it was running, started again.
# A parked name that already exists (an unfinished earlier ship) is replaced, and its stale
# ledger line dropped, so one name never has two ledger entries.
ship_park_lib() {
    cat <<'SHIP_PARK_LIB'
_ship_park() {
  _sp_l=${_SP_LEDGER:-.ship-parked}
  _sp_n=$(docker inspect --format '{{.Name}}' "$1" 2>/dev/null | sed 's#^/##')
  [ -n "$_sp_n" ] || return 0
  case "$_sp_n" in *.ship-parked) return 0 ;; esac
  # scoped `up` (no `down`): this project's own containers are compose's to recreate
  if [ -n "${_SP_PROJECT:-}" ] && [ "$(docker inspect --format '{{index .Config.Labels "com.docker.compose.project"}}' "$1" 2>/dev/null)" = "$_SP_PROJECT" ]; then return 0; fi
  _sp_pol=$(docker inspect --format '{{.HostConfig.RestartPolicy.Name}}' "$1" 2>/dev/null)  || _sp_pol=no
  [ -n "$_sp_pol" ] || _sp_pol=no
  _sp_run=$(docker inspect --format '{{.State.Running}}' "$1" 2>/dev/null) || _sp_run=false
  [ "$_sp_run" = true ] || _sp_run=false
  docker rm -f "$_sp_n.ship-parked" >/dev/null 2>&1 || true
  if [ -f "$_sp_l" ]; then grep -v "^$_sp_n|" "$_sp_l" > "$_sp_l.tmp" || true; mv "$_sp_l.tmp" "$_sp_l"; fi
  docker update --restart=no "$1" >/dev/null 2>&1 || true
  docker stop -t 20 "$1" >/dev/null 2>&1 || true
  if docker rename "$1" "$_sp_n.ship-parked" >/dev/null 2>&1; then
    printf '%s|%s|%s\n' "$_sp_n" "$_sp_pol" "$_sp_run" >> "$_sp_l"
    echo "[compose] parked $_sp_n as $_sp_n.ship-parked (stopped, kept for rollback until this deploy passes its cutover gate)"
  else
    docker update --restart="$_sp_pol" "$1" >/dev/null 2>&1 || true
    [ "$_sp_run" = true ] && { docker start "$1" >/dev/null 2>&1 || true; }
    echo "[compose] ERROR: could not park $_sp_n (rename failed): put back as it was" >&2
    : > .ship-park-failed
  fi
  return 0
}
SHIP_PARK_LIB
}

ship_park_gate() {
    printf '%s\n' 'if [ -f .ship-park-failed ]; then rm -f .ship-park-failed; echo "[compose] ERROR: an old container could not be parked; refusing to start the new one over it (#1873 fail closed)" >&2; exit 1; fi'
}
