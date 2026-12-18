#!/bin/sh
# image-gc (#2166, owner directive 2026-12-18): the fleet is declarative, docker keeps NO image history. Rollback is a redeploy of the declared
# version, not a kept image. Removes every image that no RUNNING container uses, except:
#   - declared on-demand services' images   (build-vm.json services[].on_demand == true -> services[].images)
#   - declared job images                   (build-vm.json image_gc.job_images: images a scheduled job pulls by tag)
# Never touches volumes, networks or the build cache (its own cap, resource guard). Removes *.ship-parked containers that are no longer
# running once their replacement runs (the cutover gate normally does this already). Skips while a deploy is pulling or composing.
# Usage: image-gc.sh            (DRY_RUN=1 prints the plan only)
# Env: DOCKER, MANIFEST (/opt/scripts/build-vm.json), STATE_DIR (/var/lib/image-gc), PSCMD (lists process command lines), NO_ALERT
set -u
DOCKER="${DOCKER:-docker}"; MANIFEST="${MANIFEST:-/opt/scripts/build-vm.json}"; STATE_DIR="${STATE_DIR:-/var/lib/image-gc}"
JQ="${JQ:-jq}"; PSCMD="${PSCMD:-ps -eo args}"; DRY_RUN="${DRY_RUN:-0}"; ROOTFS="${ROOTFS:-/}"
log() { echo "image-gc: $*"; }
if $PSCMD 2>/dev/null | grep -Eq '^(sudo )?docker( compose| -c [^ ]+ compose)? (pull|build|buildx|load)|docker-compose (pull|up)|docker compose .* (pull|up)'; then
  log "a deploy is pulling or composing on this host: skipped"; exit 0
fi
[ -f "$MANIFEST" ] || { log "no declaration at $MANIFEST: refusing to guess which images are declared (nothing removed)"; exit 1; }
free_kb() { df -Pk "$ROOTFS" 2>/dev/null | awk 'NR==2{print $4}'; }
BEFORE=$(free_kb)
TMP=$(mktemp -d) || exit 1; trap 'rm -rf "$TMP"' EXIT
id_of() { "$DOCKER" image inspect -f '{{.Id}}' "$1" 2>/dev/null; }

# 1. images of running (or restarting / paused) containers
: > "$TMP/keep"
for c in $("$DOCKER" ps -q --filter status=running --filter status=restarting --filter status=paused 2>/dev/null); do
  "$DOCKER" inspect -f '{{.Image}}' "$c" 2>/dev/null >> "$TMP/keep"
done
# 2. declared on-demand and job images, resolved by reference (no tag means :latest)
$JQ -r '((.services // [])[] | select(.on_demand == true) | .images[]?), ((.image_gc // {}).job_images // [])[]' "$MANIFEST" > "$TMP/declared" 2>/dev/null \
  || { log "cannot read the declaration $MANIFEST (nothing removed)"; exit 1; }
while IFS= read -r ref; do
  [ -n "$ref" ] || continue
  case "${ref##*/}" in *:*) ;; *) ref="$ref:latest" ;; esac
  i=$(id_of "$ref"); [ -n "$i" ] && echo "$i" >> "$TMP/keep"
done < "$TMP/declared"
sort -u "$TMP/keep" -o "$TMP/keep"
if [ ! -s "$TMP/keep" ]; then log "no running container and no declared image found: refusing to remove everything"; exit 1; fi

# 3. parked leftovers: an exited <name>.ship-parked whose replacement <name> runs
for p in $("$DOCKER" ps -a --filter status=exited --filter status=created --format '{{.Names}}' 2>/dev/null | grep '\.ship-parked$'); do
  base="${p%.ship-parked}"
  if [ -n "$("$DOCKER" ps -q --filter "name=^${base}\$" 2>/dev/null)" ]; then
    log "parked leftover $p (replacement $base runs)"; [ "$DRY_RUN" = 1 ] || "$DOCKER" rm "$p" >/dev/null 2>&1 || true
  fi
done

# 4. every other image: untag, then remove by id (no -f: an image a stopped container still uses is refused by docker and stays)
REMOVED=0; KEPT=0
for id in $("$DOCKER" images -aq --no-trunc 2>/dev/null | sort -u); do
  if grep -qx "$id" "$TMP/keep"; then KEPT=$((KEPT+1)); continue; fi
  tags=$("$DOCKER" image inspect -f '{{range .RepoTags}}{{.}} {{end}}' "$id" 2>/dev/null)
  log "remove ${id#sha256:} ${tags:-<none>}"
  if [ "$DRY_RUN" != 1 ]; then
    for t in $tags; do "$DOCKER" rmi "$t" >/dev/null 2>&1 || true; done
    "$DOCKER" rmi "$id" >/dev/null 2>&1 || true
    [ -z "$(id_of "$id")" ] && REMOVED=$((REMOVED+1))
  fi
done
AFTER=$(free_kb)
log "kept $KEPT image(s), removed $REMOVED; free ${BEFORE:-?} KB -> ${AFTER:-?} KB (dry_run=$DRY_RUN)"
mkdir -p "$STATE_DIR" 2>/dev/null && printf '{"ts":"%s","kept":%s,"removed":%s,"free_kb_before":%s,"free_kb_after":%s,"dry_run":%s}\n' "$(date -u +%FT%TZ)" "$KEPT" "$REMOVED" "${BEFORE:-0}" "${AFTER:-0}" "$DRY_RUN" > "$STATE_DIR/last.json" 2>/dev/null
exit 0
