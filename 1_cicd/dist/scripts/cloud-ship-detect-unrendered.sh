#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/scripts/cloud-ship-detect-unrendered.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# cloud-ship-detect-unrendered.sh — for a MANUAL Ship (workflow_dispatch) at the containers tip: which services are
# still waiting for their render (#2236). Prints them space-separated; Ship defers them like the courier's `defer`
# (cloud-ship-detect-defer.sh), and their render dispatches its own Ship.
#
#   usage: cloud-ship-detect-unrendered.sh <containers checkout, at the commit to ship>
#   env:   SHIP_RENDER_PENDING  number of queued/running render-dist + courier runs; 0 = defer nothing, so a held or
#                               failed render is never deferred forever (the dist drift guard decides, as before)
#
# Waiting = its render inputs (anything but dist/) changed since the courier's watermark (refs/courier/announced) and
# no render covers that change: neither refs/courier/rendered/<svc> (render-dist records it, also when dist was already
# fresh and there is no commit) nor a later dist/ commit. A render-dist commit covers only what its "from <sha>" contains.
# Auth-plane services are never deferred: they ship only by a manual dispatch.
# A _shared/ change is a render input of every service that consumes it (#2217): the containers checkout's own
# `_shared/courier-decide.sh consumers c^ c` names them (the courier's closure, never a second copy here), and the
# newest such commit counts as that service's last render input. A checkout without that mode adds nothing.
set -euo pipefail
repo=${1:?containers checkout}
[ "${SHIP_RENDER_PENDING:-0}" -gt 0 ] 2>/dev/null || exit 0
# A courier ref points at an orphan commit whose one file `sha` names the commit (GITHUB_TOKEN may not point a ref at a
# commit whose workflow files differ from main's); a legacy ref still points at the commit itself.
courier_sha() { git -C "$repo" cat-file -p "$1:sha" 2>/dev/null || git -C "$repo" rev-parse -q --verify "$1" 2>/dev/null; }
wm=$(courier_sha refs/courier/announced) || exit 0
git -C "$repo" merge-base --is-ancestor "$wm" HEAD || exit 0
ap="$(dirname "$0")/../ship-auth-plane.json"
[ -f "$ap" ] || ap="$(dirname "$0")/../../src/ship-auth-plane.json"   # the generated dist/scripts copy
auth=" $(jq -r '.services[]' "$ap" | tr '\n' ' ')"

declare -A shared_last=()
decide="$repo/_shared/courier-decide.sh"
if [ -f "$decide" ] && grep -q 'consumers <from> <to>' "$decide"; then
  while read -r c; do   # newest first: the first commit naming a service is its newest _shared input
    for svc in $(bash "$decide" consumers "$c^" "$c" "$repo" 2>/dev/null || true); do
      [ -n "${shared_last[$svc]:-}" ] || shared_last[$svc]=$c
    done
  done < <(git -C "$repo" log --format=%H "$wm..HEAD" -- _shared)
fi

out=""
for svc in $( { git -C "$repo" diff --no-renames --name-only "$wm" HEAD | awk -F/ 'NF>1 && $2!="dist"{print $1}'; printf '%s\n' "${!shared_last[@]}"; } | sed '/^$/d' | sort -u); do
  case "$auth" in *" $svc "*) continue ;; esac
  [ -f "$repo/$svc/build.json" ] && [ -e "$repo/$svc/build.sh" ] || continue
  [ -d "$repo/$svc/dist" ] || [ -f "$repo/$svc/src/flake.nix" ] || continue
  last=$(git -C "$repo" log -1 --format=%H "$wm..HEAD" -- "$svc" ":(exclude)$svc/dist")
  sl=${shared_last[$svc]:-}
  if [ -n "$sl" ] && { [ -z "$last" ] || git -C "$repo" merge-base --is-ancestor "$last" "$sl"; }; then last=$sl; fi
  [ -n "$last" ] || continue
  covered=""
  git -C "$repo" merge-base --is-ancestor "$last" "$(courier_sha "refs/courier/rendered/$svc" || true)" 2>/dev/null && covered=1
  [ -n "$covered" ] || while read -r c subject; do
    from=$(printf '%s' "$subject" | sed -n 's/^ci(render-dist): .* from \([0-9a-f]\{7,40\}\).*/\1/p')
    git -C "$repo" merge-base --is-ancestor "$last" "${from:-$c}" 2>/dev/null && { covered=1; break; }
  done < <(git -C "$repo" log --format='%H %s' "$wm..HEAD" -- "$svc/dist")
  [ -n "$covered" ] || out="${out:+$out }$svc"
done
printf '%s' "$out"
