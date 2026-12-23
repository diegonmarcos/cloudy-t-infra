#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_ship_image_provenance.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# test_ship_image_provenance.sh — a Ship must not call an image "pushed" or
# "deployed" when the registry/VM image does not carry the source it built.
#
# Ticket #1872, run 45338386904 (cloudy-t-infra Ship, green): ghcr.io was
# unreachable from the builder, the classic-build fallback's `docker push`
# calls all failed ("unauthenticated"), and step_docker logged "Pushed", wrote
# .docker-src-hash (rsynced to the VM) and the deploy recreated the container
# on the unchanged :latest. step_docker runs under `|| return 1`, which turns
# `set -e` off for its whole body, so only an EXPLICIT status check can fail it.
#
# Runs against stubs only: no daemon, no registry, no VM.
set -u
_d="$(cd "$(dirname "$0")" && pwd)"; while [ "$_d" != "/" ] && [ ! -e "$_d/.git" ]; do _d="$(dirname "$_d")"; done
ROOT="$_d"
BUILD="$ROOT/1_cicd/src/scripts/cloud-ship-container-step-build-docker.sh"
HEALTH="$ROOT/1_cicd/src/scripts/cloud-ship-container-step-deploy-health.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT INT TERM
pass=0; fail=0
ck() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "  ok   $1"; else fail=$((fail+1)); echo "  FAIL $1 (want '$3', got '$2')"; fi; }

# ── 1) the classic-fallback push block, EXECUTED against a stub docker ──────
# Extract from the first push of the primary tag to the digest capture and run it
# inside a function; a push that fails must make the function return non-zero
# BEFORE reaching the code after the block ("Pushed" + hash marker).
awk '/docker push "\$FULL_IMAGE:\$_ptag"/ && !s {s=1} s {print} s && /_PUSHED_DIGEST="\$\(grep -oE/ {exit}' "$BUILD" > "$T/block.sh"
ck "classic push block extracted" "$([ -s "$T/block.sh" ] && echo yes || echo no)" "yes"
mkdir -p "$T/bin"
cat > "$T/bin/docker" <<'STUB'
#!/bin/sh
# push of the ref in $FAIL_REF (or any ref when FAIL_REF=all) fails like ghcr did
if [ "$1" = push ]; then
  if [ "${FAIL_REF:-}" = all ] || [ "${FAIL_REF:-}" = "$2" ]; then echo "error from registry: unauthenticated: User cannot be authenticated with the token provided." >&2; exit 1; fi
  echo "latest: digest: sha256:$(printf '%064d' 7) size: 1"; exit 0
fi
exit 0
STUB
chmod +x "$T/bin/docker"
run_block() { # $1 = FAIL_REF
  ( PATH="$T/bin:$PATH"; export FAIL_REF="$1"
    log_error() { echo "ERR $*" >&2; }
    FULL_IMAGE=r/x BINARIES_IMAGE=r/x-binaries _ptag=latest _btag=latest GIT_SHA12=abc123abc123 _PUSHLOG="$(mktemp)"
    f() { eval "$(cat "$T/block.sh")"; echo REACHED_PUSHED; }
    f 2>&1 ) | grep -x REACHED_PUSHED || true
}
ck "all pushes ok            -> build continues"            "$(run_block none)" "REACHED_PUSHED"
ck "every push rejected      -> build step FAILS"             "$(run_block all)"  ""
ck "only primary push fails  -> build step FAILS"             "$(run_block r/x:latest)" ""
ck "only -binaries push fails (the image the VM pulls) -> FAILS" "$(run_block r/x-binaries:latest)" ""
ck "only sha12 alias push fails -> FAILS"                     "$(run_block r/x-binaries:abc123abc123)" ""

# ── 2) provenance predicate, EXECUTED ────────────────────────────────────────
[ -f "$BUILD" ] && ( . "$BUILD" ) >/dev/null 2>&1
awk '/^IMAGE_SRC_HASH_LABEL=/{p=1} p&&/^step_docker\(\) \{/{exit} p{print}' "$BUILD" > "$T/prov.sh"
awk '/^_deployed_image_verdict\(\) \{/,/^}$/' "$HEALTH" > "$T/verdict.sh"
ck "provenance helpers present in the build step" "$(grep -c '^image_stale_reason()' "$T/prov.sh")" "1"
ck "deployed-image verdict present in the health step" "$(grep -c '^_deployed_image_verdict()' "$T/verdict.sh")" "1"
stale() { ( . "$T/prov.sh"; image_stale_reason "$@" >/dev/null && echo stale || echo fresh ); }
ck "label == built hash -> fresh"                      "$(stale h1-amd64 h1-amd64 100 9999)" "fresh"
ck "label != built hash -> stale"                      "$(stale h0-amd64 h1-amd64 100 9999)" "stale"
ck "legacy image older than last src commit -> stale (the #1872 shape)" "$(stale '' h1-amd64 1000 2000)" "stale"
ck "legacy image newer than last src commit -> fresh"  "$(stale '' h1-amd64 3000 2000)" "fresh"
ck "legacy image, clock skew inside 60s -> fresh"      "$(stale '' h1-amd64 1950 2000)" "fresh"
ck "commit time unknown (shallow clone) -> fresh, never a false alarm" "$(stale '' h1-amd64 1000 '')" "fresh"
ck "created unparsable -> fresh"                       "$(stale '' h1-amd64 '' 2000)" "fresh"

verdict() { # stdin = container lines; $1 = want ; $2 = src epoch
  ( . "$T/prov.sh"; . "$T/verdict.sh"; log() { :; }
    image_iso_epoch() { date -u -d "$1" +%s 2>/dev/null; }
    _deployed_image_verdict "ghcr.io/o/x ghcr.io/o/x-binaries" "$1" "$2"; echo "rc=$?" ) | tr '\n' ' '
}
OLD='x|ghcr.io/o/x-binaries:latest||2026-11-12T10:00:00Z'
NEW='x|ghcr.io/o/x-binaries:latest|h1-amd64|2026-11-24T06:30:00Z'
SRC=$(date -u -d 2026-11-24T06:08:00Z +%s)
ck "running unlabelled 11-12 image vs 11-24 source -> STALE, rc=1" "$(printf '%s\n' "$OLD" | verdict h1-amd64 "$SRC")" "STALE x unlabelled image created at epoch $(date -u -d 2026-11-12T10:00:00Z +%s) predates the last source commit (epoch $SRC) rc=1 "
ck "running image labelled with the built hash -> rc=0"           "$(printf '%s\n' "$NEW" | verdict h1-amd64 "$SRC")" "rc=0 "
ck "running image labelled with another hash -> STALE"            "$(printf '%s\n' "$NEW" | verdict h2-amd64 "$SRC" | cut -c1-8)" "STALE x "
ck "the running container's image is gone from the host -> red, named" \
   "$(printf 'x|ghcr.io/o/x-binaries@sha256:aa|__image_gone__|\n' | verdict h1-amd64 "$SRC")" "STALE x its image is not on the host any more (removed under the running container) rc=1 "
ck "the probe reports an uninspectable image instead of dropping the container" "$(grep -c '|| m="__image_gone__|"' "$HEALTH")" 1
ck "a sidecar from another repo is not judged"                    "$(printf 'side|docker.io/library/redis:7||2020-01-01T00:00:00Z\n' | verdict h1-amd64 "$SRC")" "rc=0 "
ck "digest-pinned ref of the built repo is judged"                "$(printf 'x|ghcr.io/o/x-binaries@sha256:aa||2020-01-01T00:00:00Z\n' | verdict h1-amd64 "$SRC" | cut -c1-8)" "STALE x "

# ── 3) wiring: every build path stamps the labels; skip path + deploy use them ──
ck "buildx path stamps labels"            "$(grep -c '"${LABEL_ARGS_ARR\[@\]}" \\' "$BUILD")" "2"
ck "remote ssh build stamps labels"       "$(grep -c '\$BUILD_ARGS_STR \$LABEL_ARGS_STR \.' "$BUILD")" "1"
ck "skip path verifies the registry image" "$(grep -c 'image_stale_reason "\$_chk_label"' "$BUILD")" "1"
ck "step_docker hash is the shared function" "$(grep -c 'LOCAL_HASH="\$(docker_src_hash "\$ARCH")"' "$BUILD")" "1"
ck "health step runs the running-image guard" "$(grep -c '^            assert_deployed_image_carries_source || return 1' "$HEALTH")" "1"
ck "buildx pipeline cannot hide a failure behind pipefail-off" "$(grep -c 'if ( set -o pipefail; docker buildx build' "$BUILD")" "1"


# ── a delayed run (Ship 51135031592): it deploys ITS source or nothing; a newer deploy is never overwritten ──
ENGINE="$ROOT/1_cicd/src/scripts/cloud-ship-container-engine.sh"
DSHA="$ROOT/1_cicd/src/scripts/cloud-ship-deployed-sha.sh"
awk '/^pin_source_image\(\) \{/,/^}$/' "$ENGINE" > "$T/pin.sh"
pin() { # $1 = registry table "ref label digest" lines; prints "rc image"
  printf 'image: ghcr.io/o/x-binaries:latest\n' > "$T/c.yml"; printf '%s\n' "$1" > "$T/reg"
  ( . "$T/pin.sh"; log() { :; }; log_warn() { :; }; log_error() { :; }; docker_src_hash() { echo h-run; }
    _registry_image_info() { awk -v r="$1" '$1==r {print $2, $3; f=1} END {exit !f}' "$T/reg"; }
    COMPOSE_FILE="$T/c.yml" DOCKER_IMAGE=x DOCKER_REGISTRY=ghcr.io/o
    rc=0; pin_source_image || rc=$?; echo "$rc $(sed 's/^image: //' "$T/c.yml")" )
}
R=ghcr.io/o/x-binaries
ck "delayed older run: :latest is newer -> pins ITS OWN build, no downgrade of its pairing" \
   "$(pin "$R:latest h-new sha256:new"$'\n'"$R:src-h-run h-run sha256:run")" "0 $R@sha256:run"
ck "not built by this run: :latest still carries the source -> its digest" "$(pin "$R:latest h-run sha256:last")" "0 $R@sha256:last"
ck "provenance mismatch: no image carries this run's source -> red, compose untouched" \
   "$(pin "$R:latest h-new sha256:new")" "1 $R:latest"
ck "the deploy verb pins before it touches the VM" "$(grep -c 'pin_source_image || exit 1' "$ENGINE")" "1"
ck "every build path tags src-<hash>" "$([ "$(grep -c 'src-\$LOCAL_HASH' "$BUILD")" -ge 4 ] && echo yes)" "yes"

# ── unchanged service and sidecars (Ship 51160023597): what the Build job recorded is what the Deploy pins ──
pin2() { # $1 = compose, $2 = registry table "ref label digest"; DOCKER_IMAGE=$3; prints "rc | images | pinned-hash"
  printf '%s\n' "$1" > "$T/c.yml"; printf '%s\n' "$2" > "$T/reg"
  ( . "$T/pin.sh"; log() { :; }; log_warn() { :; }; log_error() { :; }; docker_src_hash() { echo h-deploy; }
    _registry_image_info() { awk -v r="$1" '$1==r {print $2, $3; f=1} END {exit !f}' "$T/reg"; }
    COMPOSE_FILE="$T/c.yml" DOCKER_IMAGE="$3" DOCKER_REGISTRY=ghcr.io/o DOCKER_ARCH=arm64 GITHUB_RUN_ID=77
    rc=0; pin_source_image || rc=$?; echo "$rc $(sed 's/^image: //' "$T/c.yml" | tr '\n' ' ')${PINNED_SRC_HASH:-}" )
}
SC=ghcr.io/o/s-sorter-binaries
COMPOSE=$'image: upstream/server:v1\nimage: '"$SC"':latest'
ck "service unchanged in this run: the image Build judged is pinned although Deploy hashes differently and :latest moved" \
   "$(pin2 "$COMPOSE" "$SC:run-77-arm64 h-build sha256:judged"$'\n'"$SC:latest h-newer sha256:newer" s-sorter-binaries)" \
   "0 upstream/server:v1 $SC@sha256:judged h-build"
ck "sidecar of another run's tag is not taken: refused" \
   "$(pin2 "$COMPOSE" "$SC:run-76-arm64 h-old sha256:old"$'\n'"$SC:latest h-newer sha256:newer" s-sorter-binaries)" \
   "1 upstream/server:v1 $SC:latest "
M=ghcr.io/o/m
ck "multi-image service: each repo pins its own record, the upstream sidecar is untouched" \
   "$(pin2 $'image: '"$M"$':latest\nimage: '"$M"$'-binaries:latest\nimage: redis:7' "$M:run-77-arm64 h1 sha256:a"$'\n'"$M-binaries:run-77-arm64 h1 sha256:b" m)" \
   "0 $M@sha256:a $M-binaries@sha256:b redis:7 h1"
ck "no run record: the source tag still pins"  "$(pin2 "$COMPOSE" "$SC:src-h-deploy h-deploy sha256:src" s-sorter-binaries)" "0 upstream/server:v1 $SC@sha256:src h-deploy"
ck "provenance judges against the pinned image's source" "$(grep -c 'want="\${PINNED_SRC_HASH:-' "$HEALTH")" "1"
ck "the build job receives the run id" "$(awk '/^  build:/{b=1} /^  deploy:/{b=0} b && /-e GITHUB_RUN_ID/{n++} END{print n+0}' "$ROOT/1_cicd/src/cicd/ship.yml")" "1"
ck "unchanged services are recorded by the build probe" "$(awk '/^step_src_fresh\(\) \{/,/^}$/' "$BUILD" | grep -c record_run_image)" "1"

sup() { bash "$DSHA" superseded "$@" >/dev/null && echo skip || echo deploy; }
G="$T/repo"; mkdir -p "$G"; git -C "$G" init -q
# retry also asks current origin main (run 51260767227): the fixture repo is its own origin
git -C "$G" symbolic-ref HEAD refs/heads/main; git -C "$G" remote add origin "$G"
gc() { echo "$1" > "$G/f"; git -C "$G" add f && git -C "$G" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -qm "$1" && git -C "$G" rev-parse HEAD; }
C1=$(gc c1); C2=$(gc c2)
ck "older run than the last successful deploy -> skipped" "$(sup "$G" "$C2" "$C1" 200 100)" "skip"
ck "newer run -> deploys"                                 "$(sup "$G" "$C1" "$C2" 100 200)" "deploy"
ck "re-run of the same run -> deploys"                    "$(sup "$G" "$C1" "$C1" 200 200)" "deploy"
ck "same commit, older run (config only) -> skipped"      "$(sup "$G" "$C1" "$C1" 200 100)" "skip"
ck "old marker without a run id: newer commit deployed -> skipped" "$(sup "$G" "$C2" "$C1" '' 100)" "skip"
ck "old marker without a run id: older commit deployed -> deploys" "$(sup "$G" "$C1" "$C2" '' 100)" "deploy"
ck "NEWER run pinned to an OLDER commit than deployed (gdelt) -> skipped" "$(sup "$G" "$C2" "$C1" 100 200)" "skip"
retry() { bash "$DSHA" retry "$G" . "$1" "$2" >/dev/null 2>&1 && echo retry || echo no; }
mkdir -p "$G/src"; gs() { echo "$1" > "$G/src/a"; git -C "$G" add src && git -C "$G" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -qm "$1" && git -C "$G" rev-parse HEAD; }
C3=$(gs c3); C4=$(gs c4)
ck "a failed deploy is retried forward"                 "$(retry "$C3" "$C4")" "retry"
ck "a retry never deploys a tree older than deployed"   "$(retry "$C4" "$C3")" "no"
ck "never deployed -> deploys"                            "$(sup "$G" '' "$C1" '' 100)" "deploy"
ck "the dispatcher asks before every deploy"              "$(grep -c '"\$_DS_HELPER" superseded' "$ROOT/1_cicd/src/scripts/cloud-ship-ci-builder-dispatch.sh")" "1"

# ── on-demand containers stay stopped after a deploy (#2133: a deploy left the embeddings model running) ──
COMPOSE_STEP="$ROOT/1_cicd/src/scripts/cloud-ship-container-step-deploy-compose.sh"
awk '/^on_demand_containers\(\) \{/,/^}$/' "$COMPOSE_STEP" > "$T/od.sh"
awk '/^stop_on_demand_containers\(\) \{/,/^}$/' "$COMPOSE_STEP" >> "$T/od.sh"
awk '/^_container_liveness\(\) \{/,/^}$/' "$HEALTH" > "$T/live.sh"
mkdir -p "$T/od/plain"
echo '{"containers":{"front":{"container_name":"e-front"},"app":{"container_name":"e-api","on_demand":true}}}' > "$T/od/build.json"
echo '{"containers":{"app":{"container_name":"x"}}}' > "$T/od/plain/build.json"
odrun() { ( . "$T/od.sh"; log() { :; }; log_error() { :; }; ssh_with_retry() { echo "$2" >> "$T/od.cmd"; }; : > "$T/od.cmd"
  SERVICE_DIR="$1" DEPLOY_HOST=h; stop_on_demand_containers; cat "$T/od.cmd" ); }
ck "a deploy stops the on-demand backend and only it" "$(odrun "$T/od")" "docker stop e-api  >/dev/null"
ck "a service without on-demand containers: nothing is stopped" "$(odrun "$T/od/plain")" ""
live() { ( . "$T/live.sh"; printf '%s\n' "$1" | _container_liveness "e-front e-api" "" "e-api" >/dev/null && echo live || echo dead ); }
ck "stopped on-demand backend is not a dead deploy"  "$(live $'/e-front|running|0\n/e-api|exited|143')" "live"
ck "the front must still run"                        "$(live $'/e-front|exited|1\n/e-api|exited|143')" "dead"
ck "a missing on-demand container is still reported" "$( . "$T/live.sh"; printf '/e-front|running|0\n' | _container_liveness "e-front e-api" "" "e-api" | grep -c 'MISSING e-api')" "1"
ck "the deploy step calls it" "$(grep -c '^    stop_on_demand_containers || return 1' "$COMPOSE_STEP")" "1"

# ── a cancelled deploy removes its own builder container and only it (run 51232494062 kept deploying) ──
ck "deploy builder is named after its own run, and removed by that name on any outcome" "$(python3 - "$ROOT/1_cicd/src/cicd/ship.yml" <<'PY'
import sys,yaml
steps=yaml.safe_load(open(sys.argv[1]))["jobs"]["deploy"]["steps"]
ship=next(s for s in steps if s.get("name")=="Ship via cloud-builder")
rm=next(s for s in steps if s.get("name")=="Remove this run's builder container")
name=ship["env"]["BUILDER_NAME"]
ok = ('--name "$BUILDER_NAME"' in ship["run"] and rm["env"]["BUILDER_NAME"]==name and "github.run_id" in name and "github.run_attempt" in name
      and "matrix.vm" in name and rm["if"].startswith("always()") and 'docker rm -f "$BUILDER_NAME"' in rm["run"]
      and "docker ps" not in rm["run"] and steps.index(rm)>steps.index(ship))
print("yes" if ok else "no")
PY
)" "yes"

echo "--- $pass passed, $fail failed"
[ "$fail" -eq 0 ]
