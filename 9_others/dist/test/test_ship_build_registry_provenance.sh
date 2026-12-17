#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_ship_build_registry_provenance.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2105: the Build job has no WireGuard, so it cannot read the deployed-sha markers the Deploy job uses to retry a
# failed deploy. Build printed "SKIP am-api (unchanged)" and Deploy printed "RETRY am-api", pulled an image nobody
# had built, and provenance failed STALE on every later ship (Ship 49991790250). Build now judges a service the
# diff calls unchanged by the REGISTRY image: its io.cloud.src-hash label against docker_src_hash, through the
# engine's src-fresh verb (same hash and same predicate as the post-deploy provenance check).
# Checks (each proven red by a mutation of a copy): stale label -> built; fresh label -> skipped; image absent ->
# built; registry unreadable -> warns, no rebuild; a failed markers read warns; the dispatcher wires the probe.
# Usage: bash 9_others/test/test_ship_build_registry_provenance.sh
set -u
ROOT="$(cd "$(dirname "$0")" && pwd)"
while [ ! -d "$ROOT/1_cicd/src/scripts" ] && [ "$ROOT" != "/" ]; do ROOT="$(dirname "$ROOT")"; done
S="$ROOT/1_cicd/src/scripts"
pass=0; fail=0
ck() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "  ok   $1"; else fail=$((fail+1)); echo "  FAIL $1 (want '$3', got '$2')"; fi; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

# A fake service wired to the REAL engine, and a stub docker serving a canned registry config blob.
mk_scripts() { # mk_scripts <dir> : copy of the scripts, mutable
  mkdir -p "$1"; cp "$S"/cloud-ship-*.sh "$1"/
}
mk_svc() { # mk_svc <scripts-dir> <name>
  local d="$T/as/$2"; mkdir -p "$d/src" "$T/bin"
  echo hi > "$d/src/a"
  echo '{"docker":{"registry":"ghcr.io/o","image":"am","arch":"arm64"},"deploy":{"host":"","remote_path":""}}' > "$d/build.json"
  ln -sf "$1/cloud-ship-container-engine.sh" "$d/build.sh"
}
mkdir -p "$T/bin"
cat > "$T/bin/docker" <<'EOS'
#!/bin/bash
# stub: `docker buildx imagetools inspect --format .. <ref>` -> $REG_MODE decides the answer
case "$REG_MODE" in
  label:*) printf '{"linux/arm64":{"architecture":"arm64","created":"2026-01-01T00:00:00Z","config":{"Labels":{"io.cloud.src-hash":"%s"}}}}\n' "${REG_MODE#label:}"; exit 0 ;;
  missing) echo "ERROR: ghcr.io/o/am:latest: not found" >&2; exit 1 ;;
  denied)  echo "ERROR: unauthorized: authentication required" >&2; exit 1 ;;
esac
EOS
chmod +x "$T/bin/docker"
SC="$T/scripts"; mk_scripts "$SC"; mk_svc "$SC" svc
want="$(PATH="$T/bin:$PATH" REG_MODE=label:x bash "$T/as/svc/build.sh" src-fresh 2>&1 | sed -n 's/.*source hashes to //p' | head -1)"
ck "engine computes a source hash" "$([ -n "$want" ] && echo yes || echo no)" yes

word() { # word <scripts-dir> <REG_MODE> -> build | skip   (what the Build dispatcher would do)
  PATH="$T/bin:$PATH" REG_MODE="$2" bash "$1/cloud-ship-deployed-sha.sh" registry-stale "$T/as/svc/build.sh" >"$T/out" 2>"$T/err" && echo build || echo skip
}
verdicts() { printf '%s %s %s %s' "$(word "$1" label:5685f7d25546395c-arm64)" "$(word "$1" "label:$want")" "$(word "$1" missing)" "$(word "$1" denied)"; }
ck "stale label built, fresh label skipped, image missing built, registry unreadable not rebuilt" "$(verdicts "$SC")" "build skip build skip"
word "$SC" denied >/dev/null
ck "registry unreadable warns loudly" "$(grep -c '^::warning::' "$T/err")" 1

# Mutation: a predicate that calls every image fresh must turn the stale checks red.
M1="$T/m1"; mk_scripts "$M1"; mk_svc "$M1" svc
sed -i 's|if _why="$(image_stale_reason "$_label" "$_want"|if false \&\& _why="$(image_stale_reason "$_label" "$_want"|' "$M1/cloud-ship-container-step-build-docker.sh"
ck "mutation: a never-stale predicate is caught" "$(word "$M1" label:5685f7d25546395c-arm64)" skip
# Mutation: a helper that swallows the unreadable-registry case silently must lose the warning.
M2="$T/m2"; mk_scripts "$M2"; mk_svc "$M2" svc
sed -i 's|^      \*) echo "::warning::registry provenance|      *) echo "registry provenance|' "$M2/cloud-ship-deployed-sha.sh"
word "$M2" denied >/dev/null
ck "mutation: a silent unreadable-registry is caught" "$(grep -c '^::warning::' "$T/err")" 0

# A failed markers read (no route to the VM, the Build job's situation) must say so.
mkdir -p "$T/fb"; printf '#!/bin/sh\nexit 255\n' > "$T/fb/ssh"; chmod +x "$T/fb/ssh"
PATH="$T/fb:$PATH" bash "$SC/cloud-ship-deployed-sha.sh" read oci-apps >"$T/out" 2>"$T/err"; rc=$?
ck "failed markers read warns" "$(grep -c '^::warning::deployed-sha markers NOT read' "$T/err")" 1
ck "failed markers read does not fail the ship" "$rc" 0
printf '#!/bin/sh\nprintf "./infra-ai_am-api:abc\\n"\n' > "$T/fb/ssh"
ck "successful markers read returns the markers, no warning" "$(PATH="$T/fb:$PATH" bash "$SC/cloud-ship-deployed-sha.sh" read oci-apps 2>&1)" "infra-ai_am-api:abc"
sed 's|^    if \[ "\$_rc" -ne 0 \]; then|    if false; then|' "$SC/cloud-ship-deployed-sha.sh" > "$T/silent.sh"
printf '#!/bin/sh\nexit 255\n' > "$T/fb/ssh"
ck "mutation: a silent markers read is caught" "$(PATH="$T/fb:$PATH" bash "$T/silent.sh" read oci-apps 2>&1 | grep -c '^::warning::')" 0

# Wiring: the dispatcher probes the unchanged services of a ship-build and turns a stale one into RETRY.
D="$S/cloud-ship-ci-builder-dispatch.sh"
wired() { grep -q 'registry-stale' "$1" && grep -q 'RETRY \$name (diff says unchanged, but the registry image is' "$1" && echo yes || echo no; }
ck "dispatcher wires the registry probe and RETRY" "$(wired "$D")" yes
sed 's|registry-stale|registry-noop|' "$D" > "$T/d.sh"
ck "mutation: an unwired dispatcher is caught" "$(wired "$T/d.sh")" no
ck "dispatcher reads markers through the loud helper" "$(grep -c '_DS_HELPER" read "\$VM"' "$D")" 1
echo "  passed $pass, failed $fail"
[ "$pass" -gt 0 ] && [ "$fail" -eq 0 ]
