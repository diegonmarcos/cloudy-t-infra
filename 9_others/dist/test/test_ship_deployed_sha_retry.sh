#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_ship_deployed_sha_retry.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# A failed deploy must be retried on the next run. Change detection used to diff
# only the last commit, so once a deploy failed the next run said "SKIP caddy
# (unchanged)" for ever. The per-VM/per-service deployed-sha marker
# (cloud-ship-deployed-sha.sh, written by the dispatcher after a green deploy)
# makes detection compare against the last SUCCESSFULLY deployed commit.
# Usage: bash 9_others/test/test_ship_deployed_sha_retry.sh
set -eu
# Resolve the repo root by walking up to the dir holding 1_cicd/: the same test runs from
# 9_others/test/ (source) and 9_others/dist/test/ (generated copy), which sit at different depths.
ROOT="$(cd "$(dirname "$0")" && pwd)"
while [ ! -d "$ROOT/1_cicd/src/scripts" ] && [ "$ROOT" != "/" ]; do ROOT="$(dirname "$ROOT")"; done
H="$ROOT/1_cicd/src/scripts/cloud-ship-deployed-sha.sh"
pass=0; fail=0
ck() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "  ok   $1"; else fail=$((fail+1)); echo "  FAIL $1 (want '$3', got '$2')"; fi; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
g() { git -C "$T" -c user.email=t@t -c user.name=t "$@"; }
g init -q; mkdir -p "$T/caddy/src" "$T/other/src"
echo 1 > "$T/caddy/src/a"; echo 1 > "$T/other/src/a"; g add -A; g commit -qm c1; C1=$(g rev-parse HEAD)
echo 2 > "$T/caddy/src/a"; g commit -qam c2-caddy   # the deploy of this one "failed"
echo 2 > "$T/other/src/a"; g commit -qam c3-other; C3=$(g rev-parse HEAD)
# retry asks CURRENT origin main whether the run's tree is still the service's tree
g branch -M main; g remote add origin "$T"

r() { bash "$H" retry "$T" "$@" >/dev/null 2>&1 && echo retry || echo skip; }
ck "failed deploy (marker=c1, caddy changed in c2) is retried at c3" "$(r caddy "$C1" "$C3")" retry
ck "service deployed at head is skipped" "$(r caddy "$C3" "$C3")" skip
ck "other changed in c3 after marker=c2 is retried" "$(r other "$(g rev-parse HEAD~1)" "$C3")" retry
ck "no marker never mass-deploys on rollout" "$(r caddy "" "$C3")" skip
ck "unknown marker sha is skipped" "$(r caddy deadbeefdeadbeefdeadbeefdeadbeefdeadbeef "$C3")" skip
ck "caddy untouched between c2 and c3 is skipped" "$(r caddy "$(g rev-parse HEAD~1)" "$C3")" skip
ck "lookup picks the service's marker" "$(bash "$H" lookup "$(printf 'caddy:abc\nother:def')" other)" def

# Wiring: the dispatcher the workflows run must read and write the marker.
for d in 1_cicd/src/scripts 1_cicd/dist/scripts; do
  f="$ROOT/$d/cloud-ship-ci-builder-dispatch.sh"
  ck "$d: dispatcher reads markers and retries" "$(grep -c 'cloud-ship-deployed-sha\|_DS_HELPER" retry' "$f" | awk '{print ($1>=2)?"yes":"no"}')" yes
  ck "$d: marker is written only inside the OK branch" \
     "$(awk '/echo "OK \$name"/{o=1} o&&/\.ship-deployed/{print "yes"; exit} /FAIL \$name/{print "no"; exit}' "$f")" yes
done
# #1989: the Build job must read the markers too. A service the build diff calls "unchanged" but whose last
# deploy failed was skipped by Build and retried by Deploy, which then pulled an image nobody built
# (cloudy-ai-claude-api, provenance STALE). The marker read must not be gated on the ship-build verb.
reads_markers_for_build() { awk '/^_MARKERS=""/{m=1;next} m&&/^if /{print ($0 ~ /ship-build/) ? "no" : "yes"; exit}' "$1"; }
for d in 1_cicd/src/scripts 1_cicd/dist/scripts; do
  ck "$d: Build verb reads the deployed-sha markers" "$(reads_markers_for_build "$ROOT/$d/cloud-ship-ci-builder-dispatch.sh")" yes
done
# Mutation: re-gating the read on ship-build must turn the check red.
sed 's|^if \[ -n "\$_DEPLOY_HEAD" \]; then|if [ "$SHIP_VERB" != "ship-build" ] \&\& [ -n "$_DEPLOY_HEAD" ]; then|' \
  "$ROOT/1_cicd/src/scripts/cloud-ship-ci-builder-dispatch.sh" > "$T/mut.sh"
ck "mutation: gating the marker read on ship-build is caught" "$(reads_markers_for_build "$T/mut.sh")" no

# ── Replay of run 51260767227 (2026-12-23): the apply-era tree must not be deployed ──
# marker = the last green deploy (shadow); the run is pinned to a later tree that says apply and does not list
# the service; main has since gone back to shadow. The dispatcher's OWN selection loop is run.
R="$T/replay"; mkdir -p "$R/a_solutions"; A="$R/a_solutions"; S=user-comm_cloud-mail-intel-api
a() { git -C "$A" -c user.email=t@t -c user.name=t "$@"; }
a init -q; a remote add origin "$A"; mkdir -p "$A/$S/src" "$A/$S/dist" "$A/listed/src" "$A/_shared"
echo shadow > "$A/$S/build.json"; echo 1 > "$A/listed/src/a"; echo 1 > "$A/_shared/engine.nix"; a add -A; a commit -qm 7460b54d-shadow; a branch -M main; MARK=$(a rev-parse HEAD)
echo apply > "$A/$S/build.json"; a commit -qam 606d27d2-apply; echo 2 > "$A/listed/src/a"; a commit -qam 0d52ed70-render; PIN=$(a rev-parse HEAD)
echo shadow2 > "$A/$S/build.json"; a commit -qam 5f1abb4f-shadow; NEW=$(a rev-parse HEAD)
# replay <dispatcher> <helper> <head>: prints the service dirs the selection loop queues
replay() {
  awk '/^SHIP_CMDS=\$\(mktemp\)/{o=1} o{print} o&&/^done <<< "\$SERVICES"/{exit}' "$1" > "$T/loop.sh"
  mkdir -p "$T/res"
  SERVICES="listed|listed
$S|cloud-mail-intel-api" CHANGED_DIRS=listed _MARKERS="$S:$MARK" _DS_HELPER="$2" _DEPLOY_HEAD="$3" REPO_ROOT="$R" \
    SHIP_VERB=ship FILTER="" _REG_STALE=/dev/null RESULTS_DIR="$T/res" \
    bash -c '. "$0" >/dev/null 2>&1; cut -d"|" -f1 "$SHIP_CMDS" | tr "\n" " "; rm -f "$SHIP_CMDS"' "$T/loop.sh"
}
D="$ROOT/1_cicd/src/scripts/cloud-ship-ci-builder-dispatch.sh"
ck "replay 51260767227: the apply-era tree of the unlisted service is NOT deployed" "$(replay "$D" "$H" "$PIN")" "listed "
a checkout -q --detach "$PIN"
ck "replay with the builder's detached pinned checkout: still not deployed" "$(replay "$D" "$H" "$PIN")" "listed "
a checkout -q main
a reset -q --hard "$PIN"
ck "a failed deploy is still retried while the run's tree is current main" "$(replay "$D" "$H" "$PIN")" "listed $S "
# src ahead of its render at main's own head (am-api in runs 51265127681/51265650022): nothing to build yet
mkdir -p "$A/$S"; touch "$A/$S/build.sh"; mkdir -p "$A/$S/dist"; echo d1 > "$A/$S/dist/c"; a add -A; a commit -qm rendered
a update-ref refs/courier/announced HEAD; echo 2 > "$A/$S/src/x"; a add -A; a commit -qm src-only; WAIT=$(a rev-parse HEAD)
ck "src ahead of its render: not retried" "$(replay "$D" "$H" "$WAIT")" "listed "
ck "src ahead of its render: not retried by the dist copy either" "$(bash "$ROOT/1_cicd/dist/scripts/cloud-ship-deployed-sha.sh" current "$A" "$S" "$WAIT" 2>/dev/null; echo $?)" 1
mkdir -p "$T/m/scripts"; cp "$ROOT/1_cicd/src/ship-auth-plane.json" "$T/m/"; cp "$(dirname "$H")/cloud-ship-detect-unrendered.sh" "$T/m/scripts/"
grep -v 'case " $waiting "' "$H" > "$T/m/scripts/norender.sh"
ck "mutation: without the render check it is retried" "$(replay "$D" "$T/m/scripts/norender.sh" "$WAIT")" "listed $S "
echo d2 > "$A/$S/dist/c"; a commit -qam "ci(render-dist): re-render $S/dist from ${WAIT:0:12} [skip ci]"
ck "once rendered it is retried again" "$(replay "$D" "$H" "$(a rev-parse HEAD)")" "listed $S "
a reset -q --hard "$NEW"
a remote set-url origin "$T/nowhere"
ck "main unreadable: the unlisted service is not added" "$(replay "$D" "$H" "$PIN")" "listed "
a remote set-url origin "$A"
grep -v 'is_current "$as" "$dir" "$head" || exit 1' "$H" > "$T/nocur.sh"
ck "mutation: without the current-main check the apply-era tree ships (red proven)" "$(replay "$D" "$T/nocur.sh" "$PIN")" "listed $S "
for d in 1_cicd/src/scripts 1_cicd/dist/scripts; do
  ck "$d: the registry-stale retry also asks for the current tree" "$(grep -c '_DS_HELPER" current ' "$ROOT/$d/cloud-ship-ci-builder-dispatch.sh")" 1
done
echo "  passed $pass, failed $fail"
[ "$pass" -gt 0 ] && [ "$fail" -eq 0 ]
