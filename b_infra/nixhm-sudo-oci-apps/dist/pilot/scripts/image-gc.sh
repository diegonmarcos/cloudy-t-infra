#!/bin/sh

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : src/modules/scripts/image-gc.sh
# ║   Engine : b_infra/_shared/vm-pilot/build.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# image-gc (#2166, owner directive 2026-12-18): the fleet is declarative, docker keeps NO image history. Rollback is a redeploy of the declared
# version, not a kept image. Removes every image that no RUNNING container uses, except:
#   - declared on-demand services' images   (build-vm.json services[].on_demand == true -> services[].images)
#   - declared job images                   (build-vm.json image_gc.job_images: images a scheduled job pulls by tag)
#   - images a deployed compose file names  (COMPOSE_ROOT/<service>/compose|.yml, not .retired): a parallel deploy pulls its
#     pinned digest BEFORE its container runs, and this gc deleted that image under it (matrix-element, 2026-12-23)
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
COMPOSE_ROOT="${COMPOSE_ROOT:-/opt/containers}"
# every image a deployed (not retired) compose file names; a reference with no tag or digest means :latest
compose_refs() {
  for d in "$COMPOSE_ROOT"/*/; do
    [ -e "$d.retired" ] && continue
    cat "$d"compose/*.yml "$d"*.yml 2>/dev/null
  done | sed -n "s/^[[:space:]]*image:[[:space:]]*[\"']\{0,1\}\([^\"'[:space:]#]*\).*/\1/p" \
    | awk '/@/ {print; next} { n = split($0, p, "/"); print (p[n] ~ /:/) ? $0 : $0 ":latest" }'
}
# read at removal time, not once: the deploy writes its compose file before it pulls
declared_by_compose() {
  refs=$("$DOCKER" image inspect -f '{{range .RepoTags}}{{.}} {{end}}{{range .RepoDigests}}{{.}} {{end}}' "$1" 2>/dev/null)
  [ -n "$refs" ] || return 1
  compose_refs > "$TMP/compose"
  for r in $refs; do grep -qxF "$r" "$TMP/compose" && return 0; done
  return 1
}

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

# 3b. exited ONE-SHOT containers (init / job containers: restart policy "no", exit 0) of a compose project whose main containers all run and are
#     not unhealthy. Compose recreates them on the next deploy, so removing them is declarative-safe and frees the images they pin.
#     Kept: containers of declared on_demand services (by service/container name or by declared image), restart policies other than "no",
#     non-zero exits (diagnosis), containers with no compose project label, and every volume (docker rm without -v never removes volumes).
$JQ -r '(.services // [])[] | select(.on_demand == true) | .name, (.images[]? | .)' "$MANIFEST" > "$TMP/od" 2>/dev/null || : > "$TMP/od"
: > "$TMP/od_ids"
while IFS= read -r ref; do
  [ -n "$ref" ] || continue
  case "${ref##*/}" in *:*) ;; *) ref="$ref:latest" ;; esac
  i=$(id_of "$ref"); [ -n "$i" ] && echo "$i" >> "$TMP/od_ids"
done < "$TMP/od"
for c in $("$DOCKER" ps -a --filter status=exited --format '{{.Names}}' 2>/dev/null | grep -v '\.ship-parked$'); do
  meta=$("$DOCKER" inspect -f '{{.HostConfig.RestartPolicy.Name}}|{{.State.ExitCode}}|{{.Image}}|{{index .Config.Labels "com.docker.compose.project"}}|{{index .Config.Labels "com.docker.compose.service"}}' "$c" 2>/dev/null) || continue
  rp=${meta%%|*}; rest=${meta#*|}; ec=${rest%%|*}; rest=${rest#*|}; img=${rest%%|*}; rest=${rest#*|}; proj=${rest%%|*}; svc=${rest#*|}
  { [ "$rp" = no ] || [ -z "$rp" ]; } || continue
  [ "$ec" = 0 ] || continue
  [ -n "$proj" ] || continue
  if grep -qxF "$c" "$TMP/od" || { [ -n "$svc" ] && grep -qxF "$svc" "$TMP/od"; } || grep -qx "$img" "$TMP/od_ids"; then continue; fi
  run=$("$DOCKER" ps -q --filter "label=com.docker.compose.project=$proj" --filter status=running 2>/dev/null)
  [ -n "$run" ] || continue
  ok=1
  for m in $run; do
    h=$("$DOCKER" inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$m" 2>/dev/null)
    case "$h" in healthy|none) ;; *) ok=0 ;; esac
  done
  [ "$ok" = 1 ] || continue
  log "one-shot leftover $c (project $proj runs healthy)"; [ "$DRY_RUN" = 1 ] || "$DOCKER" rm "$c" >/dev/null 2>&1 || true
done

# 4. every other image: untag, then remove by id (no -f: an image a stopped container still uses is refused by docker and stays)
REMOVED=0; KEPT=0
for id in $("$DOCKER" images -aq --no-trunc 2>/dev/null | sort -u); do
  if grep -qx "$id" "$TMP/keep" || declared_by_compose "$id"; then KEPT=$((KEPT+1)); continue; fi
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
