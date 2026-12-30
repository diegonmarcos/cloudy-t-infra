#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_apk_container_mesh_only.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# An APK host whose web target is a container is never a public door: off-mesh it redirects, as cloud-chat does.
# (cloud-code and cloud-vault gained container targets with apk-manifest aa6793f827.) Reads the committed render.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
JSON="$ROOT/1_cloud-configs/dist/build-caddy.json"
H="${HUB_CADDYFILE:-$ROOT/a_solutions/infra-sec_caddy/dist/configs/Caddyfile}"
[ -f "$H" ] || { echo "FAIL: missing $H (check out cloud-u-containers into a_solutions)"; exit 1; }

hosts="$(jq -r '.routes[] | select(.apk and .web.kind == "container") | .domain' "$JSON")"
[ -n "$hosts" ] || { echo "FAIL: no APK host with a container target in build-caddy.json"; exit 1; }

# prints every host of $hosts whose site block in Caddyfile $1 is missing or lacks the off-mesh redirect
public() {
  local h
  for h in $hosts; do
    awk -v d="$h" '$1 == d && $2 == "{" {f=1} f && /redir @ea_offmesh / {ok=1} f && /^  }$/ {exit} END {exit !ok}' "$1" || echo "$h"
  done
}

got="$(public "$H")"
[ -z "$got" ] || { echo "FAIL: container web target rendered public: $got"; exit 1; }
echo "  ok   every container web target is mesh only ($(echo "$hosts" | wc -l))"

first="$(echo "$hosts" | head -1)"
M="$(mktemp)"; trap 'rm -f "$M"' EXIT
awk -v d="$first" '$1 == d && $2 == "{" {f=1} f && /redir @ea_offmesh / {f=0; next} {print}' "$H" > "$M"
[ "$(public "$M")" = "$first" ] || { echo "FAIL: mutant (container target rendered public) was not caught"; exit 1; }
echo "  ok   mutant: $first rendered public is red"
