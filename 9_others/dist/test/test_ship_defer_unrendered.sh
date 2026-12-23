#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_ship_defer_unrendered.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2236: Ship leaves out the services the containers courier marked as not rendered yet.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd); s="$root/1_cicd/src/scripts/cloud-ship-detect-defer.sh"; fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2', want '$3'"; fail=1; fi; }
check "nothing deferred keeps all" "$(SHIP_CANDIDATES='a b' SHIP_DEFER='' bash "$s")" "a b"
check "a deferred service is left out" "$(SHIP_CANDIDATES='a b c ' SHIP_DEFER='b' bash "$s" 2>/dev/null)" "a c"
check "a name that only contains a deferred one stays" "$(SHIP_CANDIDATES='svc-a2 svc-a' SHIP_DEFER='svc-a' bash "$s" 2>/dev/null)" "svc-a2"
check "all deferred leaves nothing" "$(SHIP_CANDIDATES='a' SHIP_DEFER='a' bash "$s" 2>/dev/null)" ""
# Manual Ship at the tip while a render is pending: the same deferral, from the watermark.
u="$root/1_cicd/src/scripts/cloud-ship-detect-unrendered.sh"
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
g() { git -C "$t" -c user.name=t -c user.email=t@t "$@"; }
g init -q -b main
for x in svc-a svc-b infra-sec_caddy; do mkdir -p "$t/$x/src" "$t/$x/dist"; echo '{}' > "$t/$x/build.json"; echo '#!/bin/sh' > "$t/$x/build.sh"; echo 1 > "$t/$x/src/c"; echo 1 > "$t/$x/dist/c"; done
g add -A; g commit -qm base; g update-ref refs/courier/announced HEAD
manual() { SHIP_RENDER_PENDING=$1 bash "$u" "$t"; }
echo 2 > "$t/svc-a/src/c"; echo 2 > "$t/infra-sec_caddy/src/c"; g commit -qam "a: src"; a=$(g rev-parse HEAD)
check "src waiting for its render is deferred, the auth plane never" "$(manual 1)" "svc-a"
check "no render pending defers nothing" "$(manual 0)" ""
echo 2 > "$t/svc-b/src/c"; g commit -qam "b: src"
echo 2 > "$t/svc-a/dist/c"; g commit -qam "ci(render-dist): re-render svc-a/dist from ${a:0:12} [skip ci]"
check "the rendered service ships, the newer one waits" "$(manual 1)" "svc-b"
echo 3 > "$t/svc-a/src/c"; g commit -qam "a: src again"; a3=$(g rev-parse HEAD~0)
echo 9 > "$t/svc-a/dist/c"; g commit -qam "ci(render-dist): re-render svc-a/dist from ${a:0:12} [skip ci]"
check "a render from before the newest src does not cover it" "$(manual 2)" "svc-a svc-b"
echo 3 > "$t/svc-b/dist/c"; g commit -qam "b: dist by hand"
check "a later dist commit by hand covers it" "$(manual 1)" "svc-a"
echo 4 > "$t/svc-b/src/c"; g commit -qam "b: src, renders to the same dist"; b4=$(g rev-parse HEAD)
check "src newer than any render waits" "$(manual 1)" "svc-a svc-b"
g update-ref refs/courier/rendered/svc-b "$b4"
check "a render with no dist change covers it" "$(manual 1)" "svc-a"
echo 5 > "$t/svc-b/src/c"; g commit -qam "b: src after that render"
check "it does not cover what came after it" "$(manual 1)" "svc-a svc-b"
g update-ref refs/courier/announced HEAD
check "nothing past the watermark, nothing deferred" "$(manual 1)" ""
y="$root/1_cicd/src/cicd/ship.yml"
for want in 'SHIP_CP_DEFER: ${{ github.event.client_payload.defer }}' 'cloud-ship-detect-defer.sh' 'cloud-ship-detect-unrendered.sh' 'ref: ${{ github.event.client_payload.after || needs.detect.outputs.containers_sha }}'; do
  grep -qF "$want" "$y" && echo "ok   ship.yml has $want" || { echo "FAIL ship.yml lacks $want"; fail=1; }
done
# the drift guard itself is untouched: the engine still refuses a committed dist/ that is not the render
grep -rq 'step_verify_committed_dist' "$root/1_cicd/src" && echo "ok   the dist drift guard is still wired" || { echo "FAIL drift guard gone"; fail=1; }
exit $fail
