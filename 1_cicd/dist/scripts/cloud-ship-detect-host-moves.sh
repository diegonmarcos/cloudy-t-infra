#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/scripts/cloud-ship-detect-host-moves.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# Print build-gha.json with each changed service's .vm taken from its PUSHED build.json deploy.host (#2071).
#
# Why: ship.yml's detect reads the service -> vm map from build-gha.json in the detect checkout. A push
# that moves a service (deploy.host gcp-proxy -> oci-apps) lands before gen-configs has refreshed that
# map, so detect put the service on its OLD VM: the old VM's deploy job skipped it (no longer its host)
# and nothing deployed on the new one (runs 48290271468, 48305724438). build.json is the declaration, so
# it wins; the engine retires the old host from the new host's job (deploy.retired_hosts), so only the
# new VM belongs in the matrix.
#
# Usage: cloud-ship-detect-host-moves.sh <build-gha.json> <services-root> "<changed dirs>"  > overlaid.json
#   A dir without a build.json, without deploy.host, or whose host is not a VM in .vms is left as is
#   (reason on stderr); an unknown host would otherwise produce a matrix entry no runner can deploy.
set -eu
gha="$1"; root="$2"; dirs="$3"
out=$(cat "$gha")
for d in $dirs; do
  bj="$root/$d/build.json"
  [ -f "$bj" ] || continue
  host=$(jq -r '.deploy.host // empty' "$bj" 2>/dev/null || true)
  [ -n "$host" ] || continue
  if ! printf '%s' "$out" | jq -e --arg h "$host" '.vms | has($h)' >/dev/null 2>&1; then
    echo "detect: $d deploy.host '$host' is not a VM in build-gha.json .vms — keeping its registered vm" >&2
    continue
  fi
  old=$(printf '%s' "$out" | jq -r --arg d "$d" '[.services[] | select(.dir == $d) | .vm] | unique | join(",")')
  [ "$old" = "$host" ] || echo "detect: $d host move $old -> $host (pushed build.json deploy.host)" >&2
  out=$(printf '%s' "$out" | jq --arg d "$d" --arg h "$host" '.services |= with_entries(if .value.dir == $d then .value.vm = $h else . end)')
done
printf '%s\n' "$out"
