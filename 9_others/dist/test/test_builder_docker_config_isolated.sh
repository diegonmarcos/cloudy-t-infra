#!/bin/sh

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_builder_docker_config_isolated.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2069: the remote (arm64-on-VM) build never logs the runner host's SSH user into ghcr.io.
#
# Incident 2026-12-09 (Ship 48268442105): oci-apps is both the arm64 runner host and a deploy VM.
# Step [5/7] of the remote build ran `docker login ghcr.io` with the job's ephemeral GITHUB_TOKEN
# (ghs_) as the SSH user, which rewrote ~/.docker/config.json, the file every `docker compose pull`
# of the deploy user reads. The ghs_ entry expired with the job, the ghcr-hygiene activation logged
# it out, and the deploy step then found "NO working ghcr.io credential on this VM".
#
# Checks (static, on the real step file, each proven by a mutation):
#   1. every host-side `docker login` in the remote build carries DOCKER_CONFIG=<job dir>
#   2. the job command exports that DOCKER_CONFIG before its `docker run` (runner-image pull)
#   3. the job dir is removed with the job's other remote files
#   4. dist/ copy == src/ after the generated header
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SRC="$ROOT/1_cicd/src/scripts/cloud-ship-container-step-build-docker.sh"
DIST="$ROOT/1_cicd/dist/scripts/cloud-ship-container-step-build-docker.sh"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT INT TERM
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "  ok   $1"; }
bad() { fail=$((fail+1)); echo "  FAIL $1"; }

check() { # file -> 0 when all three rules hold
  f=$1
  # 1. host-side logins: ssh lines that pipe the token file into docker login
  n_login=$(grep -c 'ssh \$SSH_OPTS "\$RUNNER_HOST" ".*docker login ghcr.io' "$f" || true)
  n_iso=$(grep -c 'ssh \$SSH_OPTS "\$RUNNER_HOST" ".*DOCKER_CONFIG=\$REMOTE_DOCKER_CONFIG docker login ghcr.io' "$f" || true)
  [ "$n_login" -ge 1 ] && [ "$n_login" = "$n_iso" ] || return 1
  # 2. export before the job's docker run
  awk '/^export DOCKER_CONFIG=\$REMOTE_DOCKER_CONFIG$/{e=NR} /^docker run --rm \\$/{if(!e||e>NR) bad=1; seen=1} END{exit (seen && !bad && e)?0:1}' "$f" || return 1
  # 3. cleanup
  grep -q 'rm -f \$REMOTE_TOKEN_FILE; rm -rf \$REMOTE_DOCKER_CONFIG;' "$f" || return 1
  return 0
}

if check "$SRC"; then ok "1-3 host login isolated, exported to the job, cleaned up"; else bad "1-3 rules do not hold on src"; fi

mut() { # name sed-expr
  sed -e "$2" "$SRC" > "$T/m.sh"
  if cmp -s "$SRC" "$T/m.sh"; then bad "mutation '$1' did not apply"; return; fi
  if check "$T/m.sh"; then bad "mutation '$1' NOT caught"; else ok "mutation '$1' caught"; fi
}
mut "login back into ~/.docker"  's/ DOCKER_CONFIG=\$REMOTE_DOCKER_CONFIG docker login/ docker login/'
mut "no export for docker run"   '/^export DOCKER_CONFIG=\$REMOTE_DOCKER_CONFIG$/d'
mut "job dir never removed"      's/ rm -rf \$REMOTE_DOCKER_CONFIG;//'

if [ -f "$DIST" ]; then
  if grep -qF 'DOCKER_CONFIG=$REMOTE_DOCKER_CONFIG docker login ghcr.io' "$DIST" && grep -q '^export DOCKER_CONFIG=\$REMOTE_DOCKER_CONFIG$' "$DIST"; then
    ok "4 dist carries the isolation (rebuilt from src)"
  else bad "4 dist/ is stale: run the 1_cicd dist build"; fi
fi

echo "  $pass passed, $fail failed"
[ "$fail" -eq 0 ]
