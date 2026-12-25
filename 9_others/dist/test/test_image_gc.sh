#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_image_gc.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2166 owner directive: docker keeps no image history. image-gc.sh removes every image no RUNNING container uses, keeps declared
# on-demand and job images, never touches volumes. Fake docker over a state dir; one mutation per rule.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
GC="$ROOT/b_infra/_shared/vm-pilot/src/modules/scripts/image-gc.sh"
pass=0; fail=0
ck() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "  ok   $1"; else fail=$((fail+1)); echo "  FAIL $1 (want '$3', got '$2')"; fi; }
command -v jq >/dev/null || { echo "needs jq"; exit 1; }
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
mkdir -p "$W/bin"
cat > "$W/bin/docker" <<'F'
#!/bin/bash
# fake docker. State: $S/images (id|tag tag), $S/containers (name|status|imageid). Log: $S/log
S="$FAKE_STATE"; echo "$*" >> "$S/log"
case "$1" in
  ps) q=0; all=0; for a in "$@"; do [ "$a" = -q ] && q=1; [ "$a" = -a ] && all=1; done
      if printf '%s\n' "$*" | grep -q 'label=com.docker.compose.project='; then pr=$(printf '%s' "$*" | sed 's/.*project=\([^ ]*\).*/\1/'); awk -F'|' -v p="$pr" '$2=="running"&&$6==p{print $1}' "$S/containers"
      elif [ $all = 1 ]; then awk -F'|' '$2=="exited"{print $1}' "$S/containers"
      elif printf '%s\n' "$*" | grep -q 'name=\^'; then n=$(printf '%s' "$*" | sed 's/.*name=^\([^$ ]*\)\$.*/\1/'); awk -F'|' -v n="$n" '$1==n&&$2=="running"{print $1}' "$S/containers"
      else awk -F'|' '$2=="running"{print $1}' "$S/containers"; fi ;;
  inspect) c="${@: -1}"
      if printf '%s' "$*" | grep -q RestartPolicy; then awk -F'|' -v n="$c" '$1==n{print $4 "|" $5 "|" $3 "|" $6 "|" $7}' "$S/containers"
      elif printf '%s' "$*" | grep -q 'State.Health'; then awk -F'|' -v n="$c" '$1==n{print ($8==""?"none":$8)}' "$S/containers"
      else awk -F'|' -v n="$c" '$1==n{print $3}' "$S/containers"; fi ;;
  images) awk -F'|' '{print $1}' "$S/images" ;;
  image) case "$2" in
      inspect) ref="${@: -1}"
        if printf '%s' "$*" | grep -q 'RepoTags'; then awk -F'|' -v i="$ref" '$1==i{print $2}' "$S/images"
        else awk -F'|' -v r="$ref" '{n=split($2,t," "); for(k=1;k<=n;k++) if(t[k]==r||$1==r){print $1; exit}}' "$S/images"; fi ;;
    esac ;;
  rmi) r="$2"
      used=$(awk -F'|' -v r="$r" '{n=split($2,t," "); for(k=1;k<=n;k++) if($1==r) print $1}' "$S/images")
      # by tag: drop the tag; by id: delete only when no stopped container uses it and no tag remains
      if awk -F'|' -v r="$r" '$1==r{f=1} END{exit !f}' "$S/images"; then
        if awk -F'|' -v r="$r" '$3==r{f=1} END{exit !f}' "$S/containers"; then echo "conflict: in use" >&2; exit 1; fi
        awk -F'|' -v r="$r" '$1!=r' "$S/images" > "$S/i2" && mv "$S/i2" "$S/images"
      else awk -F'|' -v r="$r" 'BEGIN{OFS="|"}{n=split($2,t," "); o=""; for(k=1;k<=n;k++) if(t[k]!=r) o=o (o?" ":"") t[k]; $2=o; print}' "$S/images" > "$S/i2" && mv "$S/i2" "$S/images"; fi ;;
  rm) awk -F'|' -v r="$2" '$1!=r' "$S/containers" > "$S/c2" && mv "$S/c2" "$S/containers" ;;
  volume|system|builder|network) echo "FORBIDDEN $*" >> "$S/forbidden"; exit 1 ;;
esac
exit 0
F
chmod +x "$W/bin/docker"
cat > "$W/ps.sh" <<'F'
#!/bin/sh
echo "/usr/bin/dockerd"
F
chmod +x "$W/ps.sh"
cat > "$W/manifest.json" <<'F'
{"services":[{"name":"emb","on_demand":true,"images":["ghcr.io/x/embed:1"]},{"name":"api","on_demand":false,"images":["ghcr.io/x/api:2"]}],
 "image_gc":{"job_images":["ghcr.io/x/reports:latest","alpine/git"]}}
F
seed() { S="$W/s"; rm -rf "$S"; mkdir -p "$S"
 cat > "$S/images" <<'F'
sha256:aaa|ghcr.io/x/api:2
sha256:bbb|ghcr.io/x/api:1
sha256:ccc|
sha256:ddd|ghcr.io/x/embed:1
sha256:eee|ghcr.io/x/reports:latest
sha256:fff|alpine/git:latest
sha256:ggg|ghcr.io/x/old-job:3
sha256:hhh|ghcr.io/x/stopped:1
F
 cat > "$S/containers" <<'F'
api|running|sha256:aaa
stoppedsvc|exited|sha256:hhh
api.ship-parked|exited|sha256:bbb
F
 : > "$S/log"; }
run() { env FAKE_STATE="$W/s" PATH="$W/bin:$PATH" DOCKER=docker MANIFEST="${MAN:-$W/manifest.json}" STATE_DIR="$W/state" COMPOSE_ROOT="${COMPOSE_ROOT_OVERRIDE:-$W/no-compose}" PSCMD="${PSCMD_OVERRIDE:-$W/ps.sh}" ROOTFS=/ ${EXTRA:-} sh "${GCSCRIPT:-$GC}" 2>&1; }
has() { awk -F'|' -v i="$1" '$1==i{f=1} END{print f?"yes":"no"}' "$W/s/images"; }

seed; o=$(run)
ck "an image used by a running container is kept" "$(has sha256:aaa)" yes
ck "an old generation (untagged-by-run, same repo) is removed" "$(has sha256:bbb)" no
ck "a <none> image is removed" "$(has sha256:ccc)" no
ck "a declared on-demand image is kept" "$(has sha256:ddd)" yes
ck "a declared job image (explicit tag) is kept" "$(has sha256:eee)" yes
ck "a declared job image (no tag means :latest) is kept" "$(has sha256:fff)" yes
ck "an undeclared stale image is removed" "$(has sha256:ggg)" no
ck "an image a stopped container still uses is refused by docker and stays (no -f)" "$(has sha256:hhh)" yes
ck "the exited .ship-parked leftover whose replacement runs is removed" "$(grep -c '^api.ship-parked|' "$W/s/containers")" 0
ck "volumes, networks, system prune and the build cache are untouched" "$(ls "$W/s/forbidden" 2>/dev/null | wc -l)" 0
ck "no docker rmi -f anywhere" "$(grep -c 'rmi -f' "$W/s/log")" 0
ck "state record written" "$(jq -r '.kept' "$W/state/last.json" 2>/dev/null)" 4
seed; o=$(EXTRA="DRY_RUN=1" run); ck "dry run removes nothing" "$(wc -l < "$W/s/images" | tr -d ' ')" 8
seed; echo "{}" > "$W/empty.json"; o=$(MAN="$W/empty.json" run); ck "no declaration: a running container still protects its image, undeclared old ones go" "$(has sha256:aaa)$(has sha256:ddd)" yesno
seed; PSCMD_OVERRIDE="$W/ps2.sh"; printf '#!/bin/sh\necho "docker compose -f x pull"\n' > "$W/ps2.sh"; chmod +x "$W/ps2.sh"; o=$(run); ck "a deploy pulling right now: nothing removed" "$(wc -l < "$W/s/images" | tr -d ' ')" 8; PSCMD_OVERRIDE=
seed; : > "$W/s/containers"; o=$(MAN="$W/empty.json" run); ck "no running container and no declaration: refuses to remove everything" "$(has sha256:ggg)" yes

# one-shot containers (#2166 step 3b): fields name|status|image|restart|exit|project|service|health
seed2() { seed
 printf '%s\n' 'sha256:iii|busybox:1.37' 'sha256:jjj|ghcr.io/x/worker:1' 'sha256:kkk|ghcr.io/x/failinit:1' 'sha256:lll|ghcr.io/x/web:1' 'sha256:mmm|ghcr.io/x/init2:1' 'sha256:nnn|ghcr.io/x/anon:1' >> "$S/images"
 cat > "$S/containers" <<'F'
api|running|sha256:aaa|always|0|proj1|api|healthy
init1|exited|sha256:iii|no|0|proj1|init|
emb-stopped|exited|sha256:ddd|no|0|proj1|emb|
worker|exited|sha256:jjj|unless-stopped|0|proj1|worker|
initfail|exited|sha256:kkk|no|1|proj1|initfail|
web|running|sha256:lll|always|0|proj2|web|unhealthy
init2|exited|sha256:mmm|no|0|proj2|init2|
anon|exited|sha256:nnn|no|0||anon|
api.ship-parked|exited|sha256:bbb|no|0|proj1|api|
F
}
has_c() { awk -F'|' -v n="$1" '$1==n{f=1} END{print f?"yes":"no"}' "$W/s/containers"; }
seed2; run >/dev/null
ck "one-shot exited container of a healthy project is removed" "$(has_c init1)" no
ck "its pinned image is then collected" "$(has sha256:iii)" no
ck "stopped container of a declared on_demand service is kept (and its image)" "$(has_c emb-stopped)$(has sha256:ddd)" yesyes
ck "exited container whose restart policy is not no is kept" "$(has_c worker)" yes
ck "exited one-shot with a non-zero exit is kept for diagnosis" "$(has_c initfail)" yes
ck "one-shot is kept while its project has an unhealthy main container" "$(has_c init2)" yes
ck "container with no compose project label is not a declared one-shot: kept" "$(has_c anon)" yes
ck "running containers are never removed" "$(has_c api)$(has_c web)" yesyes
ck "volumes untouched, no docker rm -v" "$(ls "$W/s/forbidden" 2>/dev/null | wc -l | tr -d ' ')$(grep -c 'rm -v\|rm .*--volumes' "$W/s/log")" 00
seed2; EXTRA="DRY_RUN=1" run >/dev/null; ck "dry run keeps the one-shot" "$(has_c init1)" yes

# an image a deployed compose file names is kept even with no container yet (a parallel deploy just pulled its pinned digest)
seed_compose() { seed; rm -rf "$W/co"; mkdir -p "$W/co/el/compose" "$W/co/old/compose"
 echo 'sha256:ppp|ghcr.io/x/element-binaries@sha256:c47' >> "$S/images"
 printf 'services:\n  el:\n    image: ghcr.io/x/element-binaries@sha256:c47\n  t:\n    image: "ghcr.io/x/stale"\n' > "$W/co/el/compose/docker-compose.yml"
 echo 'sha256:qqq|ghcr.io/x/stale:latest' >> "$S/images"
 printf '    image: ghcr.io/x/old-job:3\n' > "$W/co/old/compose/docker-compose.yml"; : > "$W/co/old/.retired"; }
seed_compose; COMPOSE_ROOT_OVERRIDE="$W/co" run >/dev/null
ck "a pinned digest a deployed compose names is kept before its container exists" "$(has sha256:ppp)" yes
ck "an untagged compose reference means :latest and is kept" "$(has sha256:qqq)" yes
ck "a retired service's compose protects nothing" "$(has sha256:ggg)" no
sed 's/ || declared_by_compose "\$id"//' "$GC" > "$W/mut.sh"; seed_compose; COMPOSE_ROOT_OVERRIDE="$W/co" GCSCRIPT="$W/mut.sh" run >/dev/null
ck "mutation: ignoring the deployed compose files deletes the just-pulled image" "$(has sha256:ppp)" no

# mutations
mut() { # <name> <sed expr> <check: key to expect> 
  local n="$1" e="$2" want="$3"; sed "$e" "$GC" > "$W/mut.sh"; seed; GCSCRIPT="$W/mut.sh" run >/dev/null; eval "$want"; }
mut "removes a running container's image" 's/^  if grep -qx "\$id" "\$TMP\/keep" .*; then KEPT=.*$/  if false; then continue; fi/' 'ck "mutation: ignoring the keep set is caught (docker is asked to remove a running container image)" "$(grep -c "^rmi sha256:aaa" "$W/s/log")" 1'
mut "declared on-demand image dropped from the keep set" 's|select(.on_demand == true)|select(.on_demand == false)|' 'ck "mutation: on-demand image no longer kept is caught" "$(has sha256:ddd)" no'
mut "job images ignored" 's|, ((.image_gc // {}).job_images // \[\])\[\]||' 'ck "mutation: job image no longer kept is caught" "$(has sha256:eee)" no'
mut "old generations kept" 's/^  if grep -qx "\$id" "\$TMP\/keep" .*; then KEPT=.*$/  KEPT=$((KEPT+1)); continue/' 'ck "mutation: nothing removed is caught (old generation stays)" "$(has sha256:bbb)" yes'
mut "volumes pruned" 's|^AFTER=|"$DOCKER" volume prune -f >/dev/null 2>\&1\nAFTER=|' 'ck "mutation: a volume prune is caught" "$(ls "$W/s/forbidden" 2>/dev/null | wc -l | tr -d " ")" 1'
mut "force removal" 's|"\$DOCKER" rmi "\$id"|"$DOCKER" rmi -f "$id"|' 'ck "mutation: rmi -f is caught" "$([ "$(grep -c "rmi -f" "$W/s/log")" -gt 0 ] && echo caught)" caught'
mut2() { local e="$1" want="$2"; sed "$e" "$GC" > "$W/mut.sh"; seed2; GCSCRIPT="$W/mut.sh" run >/dev/null; eval "$want"; }
mut2 's#\[ "\$ok" = 1 \] || continue##' 'ck "mutation: removing a one-shot while its service is unhealthy is caught" "$(has_c init2)" no'
mut2 's#^  if grep -qxF "\$c" .*$#  if false; then continue; fi#' 'ck "mutation: ignoring the on_demand declaration is caught" "$(has_c emb-stopped)" no'
mut2 's#{ \[ "\$rp" = no \] || \[ -z "\$rp" \]; } || continue##' 'ck "mutation: ignoring the restart policy is caught" "$(has_c worker)" no'
mut2 's#\[ "\$ec" = 0 \] || continue##' 'ck "mutation: removing failed one-shots is caught" "$(has_c initfail)" no'
mut2 's#"\$DOCKER" rm "\$c"#"$DOCKER" rm -v "$c"#' 'ck "mutation: rm -v (volume removal) is caught" "$(grep -c "rm -v" "$W/s/log")" 1'
mut2 's#^AFTER=#"$DOCKER" volume prune -f >/dev/null 2>\&1\nAFTER=#' 'ck "mutation: volume prune is caught" "$(ls "$W/s/forbidden" 2>/dev/null | wc -l | tr -d " ")" 1'
# wiring: the Ship hook runs only after the cutover gate, the timer is daily, every VM imports the module
EN="$ROOT/1_cicd/src/scripts/cloud-ship-container-engine.sh"; NX="$ROOT/b_infra/_shared/vm-pilot/src/modules/agents/image-gc.nix"; DF="$ROOT/b_infra/_shared/vm-pilot/src/modules/default.nix"
wire() { # <engine> <nix> <default>
  local o=""; [ "$(grep -c 'step_cutover_gate; CUTOVER_ARMED=""; step_retire_moved_hosts; step_image_gc' "$1")" -ge 1 ] || o="$o ROLLOUT_NO_GC"
  awk '/step_cutover_gate$/{g=1} g&&/step_image_gc$/{f=1} END{exit !f}' "$1" || o="$o SHIP_NO_GC_AFTER_GATE"
  grep -q 'OnCalendar=\*-\*-\* 04:41' "$2" || o="$o NO_DAILY_TIMER"
  grep -q "agents/image-gc.nix" "$3" || o="$o NOT_IMPORTED"
  grep -q 'step-image-gc.sh' "$1" || o="$o STEP_NOT_SOURCED"
  echo "$o"; }
ck "wiring: Ship hook after the gate, daily timer, imported, sourced" "$(wire "$EN" "$NX" "$DF")" ""
sed 's/step_retire_moved_hosts; step_image_gc/step_retire_moved_hosts/' "$EN" > "$W/en"; ck "mutation: rollout without the hook is caught" "$(wire "$W/en" "$NX" "$DF" | grep -c ROLLOUT_NO_GC)" 1
sed 's/^        step_image_gc$//' "$EN" > "$W/en"; ck "mutation: ship without the hook is caught" "$(wire "$W/en" "$NX" "$DF" | grep -c SHIP_NO_GC_AFTER_GATE)" 1
sed 's/OnCalendar=\*-\*-\* 04:41:00/OnCalendar=weekly/' "$NX" > "$W/nx"; ck "mutation: no daily timer is caught" "$(wire "$EN" "$W/nx" "$DF" | grep -c NO_DAILY_TIMER)" 1
sed 's|agents/image-gc.nix|agents/x.nix|' "$DF" > "$W/df"; ck "mutation: module not imported is caught" "$(wire "$EN" "$NX" "$W/df" | grep -c NOT_IMPORTED)" 1
echo "image-gc: passed $pass, failed $fail"; [ "$fail" -eq 0 ]
