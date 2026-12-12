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
echo "  passed $pass, failed $fail"
[ "$pass" -gt 0 ] && [ "$fail" -eq 0 ]
