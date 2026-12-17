#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_pullup_runner_exclusion.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2166 step 4: vm-images-pull-up.sh must not recreate the self-hosted runner container (gha-runner) unless it is the target:
# a deploy that runs ON that runner would kill its own job. Runs the real script (discovery and manifest mode) against a fake
# docker and a fake /opt/containers. Mutation: with the exclusion list emptied the runner IS recreated.
set -u
ROOT="$(cd "$(dirname "$0")" && pwd)"
while [ ! -d "$ROOT/b_infra/_shared/vm-pilot" ] && [ "$ROOT" != "/" ]; do ROOT="$(dirname "$ROOT")"; done
S="$ROOT/b_infra/_shared/vm-pilot/src/modules/packages/vm-images-pull-up.sh"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
pass=0; fail=0
ck() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "  ok   $1"; else fail=$((fail+1)); echo "  FAIL $1 (want '$3', got '$2')"; fi; }
mkdir -p "$W/bin" "$W/c/gha-runner" "$W/c/caddy" "$W/c/other"
for d in gha-runner caddy other; do : > "$W/c/$d/docker-compose.yml"; done
cat > "$W/bin/docker" <<'D'
#!/bin/sh
echo "$(basename "$PWD") $*" >> "$FAKE_LOG"
exit 0
D
chmod +x "$W/bin/docker"
run() { : > "$W/log"; PATH="$W/bin:$PATH" FAKE_LOG="$W/log" LOG="$W/pull.log" CONTAINERS_DIR="$W/c" "$@" sh "$S" $ARGS >/dev/null 2>&1; }
ups() { grep -c "up -d" "$W/log"; }
upped() { grep "up -d" "$W/log" | cut -d' ' -f1 | sort | tr '\n' ' '; }
ARGS=""; run env
ck "discovery: caddy and other are recreated" "$(upped)" "caddy other "
ck "discovery: the runner is not recreated" "$(grep -c '^gha-runner .*up -d' "$W/log")" 0
ARGS="gha-runner"; run env
ck "discovery: the runner IS recreated when it is the target" "$(upped)" "gha-runner "
ARGS=""; run env NO_RESTART_UNLESS_TARGET=
ck "mutation: with no exclusion the runner is recreated" "$(grep -c '^gha-runner .*up -d' "$W/log")" 1
# manifest mode
cat > "$W/m.json" <<M
{"services":[{"name":"gha-runner","compose_path":"$W/c/gha-runner","has_docker_build":false,"images":[]},{"name":"caddy","compose_path":"$W/c/caddy","has_docker_build":false,"images":[]}]}
M
ARGS="--manifest $W/m.json"; run env
ck "manifest: caddy recreated, the runner is not" "$(upped)" "caddy "
ARGS="--manifest $W/m.json gha-runner"; run env
ck "manifest: the runner is recreated when it is the target" "$(upped)" "gha-runner "
echo "pullup-runner-exclusion: passed $pass, failed $fail"; [ "$fail" -eq 0 ]
