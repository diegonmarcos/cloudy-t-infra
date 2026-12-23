#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_retired_hosts.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2063 deploy.retired_hosts: a service declared ABSENT on a host (owner order 2026-12-09, option 1-A:
# hub services off gcp-proxy for the e2-micro move). Ship ignored `enabled: false` and the host-side
# discovery (vm-images-pull-up.sh) resurrects any /opt/containers/*/ without a .retired marker, so
# postlite-* came back on the hub on 2026-11-30. This tester runs the REAL engine functions
# (service_retired_on_host, step_retire_from_host, declared_container_names, _compose_remote) against a
# fake docker and a local stand-in for ssh, and checks the dispatch guard and the reconcile skip:
#   1. retired_hosts membership is exact (listed host yes, other host no, no field no)
#   2. retire on the host: compose down, every declared container gone, .retired marker written, rc 0
#   3. a container that will not go away fails the step (rc 1), never a silent green
#   3b. a compose project that also runs an UNDECLARED container (postlite-authelia, authelia's sidecar,
#      lives in the postlite project on the hub) is refused before anything is touched (rc 1, all kept)
#   4. the engine's deploying verbs (ship, redeploy, rollout, compose, up, deploy) are routed to the
#      retire step before the main dispatch, and the build-only verbs are skipped
#   5. ship-reconcile skips a service on a VM in its retired_hosts (expected absent, not drift)
#   6. a MOVED service (deploy.host = new home, retired_hosts = old host): the old copy is retired, the new
#      home is never listed, DEPLOY_HOST is unchanged afterwards, a stuck old copy fails the ship
#   7. ship, redeploy and rollout call step_retire_moved_hosts only after step_cutover_gate
#   8. the old host gets an ssh route when the deploy job has no alias for it (wg_ip + user from
#      build-gha.json, the deploy alias's key); no route = the ship fails with nothing touched
#   9. ssh retry warnings on stdout are not read as containers; an unreachable host fails, nothing touched
# Each check is proven red by its own mutation of a copy of the scripts.
# Usage: bash 9_others/test/test_retired_hosts.sh
set -u
ROOT="$(cd "$(dirname "$0")" && pwd)"
while [ ! -d "$ROOT/1_cicd/src/scripts" ] && [ "$ROOT" != "/" ]; do ROOT="$(dirname "$ROOT")"; done
S="$ROOT/1_cicd/src/scripts"
command -v jq >/dev/null || { echo "FAIL: jq required"; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

# fake docker: state file holds the container names that exist on the "host".
mkdir -p "$T/bin"
cat > "$T/bin/docker" <<'EOF'
#!/usr/bin/env bash
st="$FAKE_STATE"; echo "docker $*" >> "$FAKE_LOG"
case "$1" in
  compose) case " $* " in *" down "*) grep -Fxv -f "$FAKE_PROJECT" "$st" > "$st.n" 2>/dev/null; mv "$st.n" "$st";; esac ;;
  rm) n="${@: -1}"; grep -Fxq "$n" "$FAKE_STUCK" 2>/dev/null && exit 1; grep -Fxv "$n" "$st" > "$st.n"; mv "$st.n" "$st" ;;
  ps) case " $* " in *"label=com.docker.compose.project="*) grep -Fx -f "$FAKE_PROJECT" "$st" ;; *) cat "$st" ;; esac ;;
esac
exit 0
EOF
chmod +x "$T/bin/docker"
# fake ssh: only `ssh -G <host>` is used by the engine functions under test. $FAKE_ALIASES lines are
# "<alias> <hostname> <identityfile>"; an unknown host resolves to itself (no alias), like real ssh -G.
cat > "$T/bin/ssh" <<'SSHEOF'
#!/usr/bin/env bash
[ "$1" = "-G" ] || exit 255
l="$(grep -m1 "^$2 " "$FAKE_ALIASES" 2>/dev/null)"
if [ -n "$l" ]; then set -- $l; echo "hostname $2"; echo "identityfile ~/.ssh/id_absent_2063_test"; echo "identityfile $3"; else echo "hostname $2"; echo "identityfile ~/.ssh/id_absent_2063_test"; fi
SSHEOF
chmod +x "$T/bin/ssh"

extract() { # extract <file> <first-line-regex> <stop-line-regex>: the lines from first up to (not incl.) stop
  awk -v a="$2" -v b="$3" '$0 ~ a {p=1} p && $0 ~ b && !($0 ~ a) {exit} p' "$1"
}

run_checks() { # run_checks <engine> <reconcile> <runtime>: prints failures, returns their count
  local EN="$1" RC="$2" RT="$3" bad=0
  local W; W="$(mktemp -d "$T/w.XXXX")"
  {
    extract "$EN" '^declared_container_names\(\)' '^# ── SSH/rsync'
    extract "$EN" '^service_retired_on_host\(\)' '^# ── Main'
    extract "$RT" '^_compose_remote\(\)' '^# C\)'
  } > "$W/fns.sh"
  cat > "$W/build.json" <<'EOF'
{ "deploy": { "host": "gcp-proxy", "remote_path": "/x", "retired_hosts": ["gcp-proxy"] },
  "containers": { "a": { "container_name": "postlite-npm" }, "b": { "container_name": "postlite-ntfy" } } }
EOF
  printf 'postlite-npm\npostlite-ntfy\ncaddy\n' > "$W/state"
  printf 'postlite-npm\npostlite-ntfy\n' > "$W/project"
  : > "$W/stuck"; : > "$W/log"
  out="$(
    export PATH="$T/bin:$PATH" FAKE_STATE="$W/state" FAKE_LOG="$W/log" FAKE_PROJECT="$W/project" FAKE_STUCK="$W/stuck"
    log() { :; }; log_error() { echo "E: $*" >&2; }
    ssh_with_retry() {
      echo "$SSH_OPTS" >> "$W/sshopts"
      [ -f "$W/unreach" ] && return 255
      [ -f "$W/noisy" ] && printf '\033[0;33m[11:57:26] WARNING: ssh exit 255 attempt 1/3 — retry in 5s\033[0m\n'
      shift; eval "$1"; }
    export FAKE_ALIASES="$W/aliases"; SSH_OPTS="-o BatchMode=yes"
    : > "$W/key"; printf 'oci-apps 10.0.0.6 %s\n' "$W/key" > "$W/aliases"
    echo '{"vms":{"gcp-proxy":{"wg_ip":"10.0.0.1","user":"diego"},"oci-mail":{"user":"x"}}}' > "$W/gha.json"
    export RETIRE_GHA_CONFIG="$W/gha.json"
    CONFIG="$W/build.json"; DEPLOY_PATH="$W/remote"; REMOTE_COMPOSE_REL="docker-compose.yml"; SERVICE_NAME=postlite
    mkdir -p "$DEPLOY_PATH"; : > "$DEPLOY_PATH/docker-compose.yml"
    . "$W/fns.sh" 2>/dev/null
    DEPLOY_HOST=gcp-proxy; service_retired_on_host && echo m1=yes || echo m1=no
    DEPLOY_HOST=oci-apps;  service_retired_on_host && echo m2=yes || echo m2=no
    DEPLOY_HOST=gcp-proxy
    step_retire_from_host 2>/dev/null; echo "r1=$?"
    echo "left1=$(tr '\n' ' ' < "$W/state")"; [ -f "$DEPLOY_PATH/.retired" ] && echo marker=yes || echo marker=no
    grep -q 'compose .*down --remove-orphans' "$W/log" && echo down=yes || echo down=no
    printf 'postlite-npm\ncaddy\n' > "$W/state"; : > "$W/project"; echo postlite-npm > "$W/stuck"
    step_retire_from_host 2>/dev/null; echo "r2=$?"
    printf 'postlite-npm\npostlite-ntfy\npostlite-authelia\n' > "$W/state"; cp "$W/state" "$W/project"; : > "$W/stuck"
    step_retire_from_host 2>/dev/null; echo "r3=$?"; echo "left3=$(tr '\n' ' ' < "$W/state")"
    jq 'del(.deploy.retired_hosts)' "$W/build.json" > "$W/b2.json"; CONFIG="$W/b2.json"
    service_retired_on_host && echo m3=yes || echo m3=no
    # 6. a MOVED service: new home oci-apps, old copy on gcp-proxy retired after the new one is up
    jq '.deploy.host = "oci-apps"' "$W/build.json" > "$W/b3.json"; CONFIG="$W/b3.json"; DEPLOY_HOST=oci-apps
    service_retired_on_host && echo m4=yes || echo m4=no
    echo "others=$(retired_other_hosts | tr '\n' ' ')"
    printf 'postlite-npm\npostlite-ntfy\ncaddy\n' > "$W/state"; printf 'postlite-npm\npostlite-ntfy\n' > "$W/project"; : > "$W/stuck"
    rm -f "$DEPLOY_PATH/.retired"
    step_retire_moved_hosts 2>/dev/null; echo "mv1=$?"; echo "home=$DEPLOY_HOST"
    echo "left4=$(tr '\n' ' ' < "$W/state")"; [ -f "$DEPLOY_PATH/.retired" ] && echo marker2=yes || echo marker2=no
    printf 'postlite-npm\ncaddy\n' > "$W/state"; : > "$W/project"; echo postlite-npm > "$W/stuck"
    step_retire_moved_hosts 2>/dev/null; echo "mv2=$?"
    jq '.deploy.retired_hosts = ["oci-apps"]' "$W/b3.json" > "$W/b4.json"; CONFIG="$W/b4.json"
    echo "others2=$(retired_other_hosts | tr '\n' ' ')"
    # 8. ssh route to the old host: no alias there -> wg_ip/user from the GHA config + the deploy key
    echo "opts1=$(retired_host_ssh_opts gcp-proxy)"
    echo "opts2=$(retired_host_ssh_opts oci-apps)"; retired_host_ssh_opts oci-apps >/dev/null 2>&1; echo "opts2rc=$?"
    retired_host_ssh_opts oci-mail >/dev/null 2>&1; echo "opts3=$?"
    CONFIG="$W/b3.json"; : > "$W/sshopts"
    printf 'postlite-npm\npostlite-ntfy\ncaddy\n' > "$W/state"; printf 'postlite-npm\npostlite-ntfy\n' > "$W/project"; : > "$W/stuck"
    step_retire_moved_hosts 2>/dev/null; echo "mv3=$?"
    grep -q -- "-o HostName=10.0.0.1 -o User=diego -o StrictHostKeyChecking=no -o IdentityFile=$W/key" "$W/sshopts" && echo route=yes || echo route=no
    jq '.deploy.retired_hosts = ["oci-mail"]' "$W/b3.json" > "$W/b5.json"; CONFIG="$W/b5.json"
    printf 'postlite-npm\ncaddy\n' > "$W/state"
    step_retire_moved_hosts 2>/dev/null; echo "mv4=$?"; echo "left5=$(tr '\n' ' ' < "$W/state")"
    # 10. #2124: an old host declared standby (config.json wg_role) is skipped, never dialled, and the ship goes on
    CONFIG="$W/b3.json"; DEPLOY_HOST=oci-apps; : > "$W/sshopts"; touch "$W/unreach"
    echo '{"vms":{"gcp-E2-f_0":{"ssh_alias":"gcp-proxy","wg_role":"standby"}}}' > "$W/cfg-standby.json"
    printf 'postlite-npm\ncaddy\n' > "$W/state"
    RETIRE_CONFIG_JSON="$W/cfg-standby.json" step_retire_moved_hosts 2>/dev/null; echo "sb1=$?"
    [ -s "$W/sshopts" ] && echo sbssh=yes || echo sbssh=no; echo "left8=$(tr '\n' ' ' < "$W/state")"
    echo '{"vms":{"gcp-E2-f_0":{"ssh_alias":"gcp-proxy","wg_role":"hub"}}}' > "$W/cfg-live.json"
    RETIRE_CONFIG_JSON="$W/cfg-live.json" step_retire_moved_hosts 2>/dev/null; echo "sb2=$?"
    rm -f "$W/unreach"
    # 9. retry warnings on stdout are not containers; an unreachable host fails with nothing touched
    CONFIG="$W/build.json"; DEPLOY_HOST=gcp-proxy; touch "$W/noisy"
    printf 'postlite-npm\npostlite-ntfy\ncaddy\n' > "$W/state"; printf 'postlite-npm\npostlite-ntfy\n' > "$W/project"
    step_retire_from_host 2>/dev/null; echo "n1=$?"; echo "left6=$(tr '\n' ' ' < "$W/state")"
    rm -f "$W/noisy"; touch "$W/unreach"
    printf 'postlite-npm\ncaddy\n' > "$W/state"
    step_retire_from_host 2>/dev/null; echo "u1=$?"; rm -f "$W/unreach"; echo "left7=$(tr '\n' ' ' < "$W/state")"
  )"
  want() { printf '%s\n' "$out" | grep -Fxq "$1" || { echo "  FAIL $2"; bad=$((bad+1)); }; }
  want sb1=0 "10 a standby old host (#2124) is skipped and the ship goes on"
  want sbssh=no "10 a standby old host is never dialled"
  want "left8=postlite-npm caddy " "10 nothing is touched on a standby old host"
  want sb2=1 "10 the same host NOT declared standby is still dialled (and fails unreachable)"
  want m1=yes "1 listed host is retired"
  want m2=no  "1 other host is not retired"
  want m3=no  "1 no retired_hosts field means not retired"
  want r1=0   "2 retire step succeeds"
  want "left1=caddy " "2 every declared container is gone, others untouched"
  want marker=yes "2 .retired marker written"
  want down=yes "2 compose down --remove-orphans ran"
  want r2=1   "3 a container that stays present fails the step"
  want r3=1   "3b a project with an undeclared container is refused"
  want "left3=postlite-npm postlite-ntfy postlite-authelia " "3b nothing is touched when refused"
  want m4=no "6 the new home of a moved service is not retired"
  want "others=gcp-proxy " "6 the old host of a moved service is listed for retirement"
  want "others2=" "6 the deploy host itself is never listed for retirement"
  want mv1=0 "6 the old copy is retired after a move"
  want home=oci-apps "6 DEPLOY_HOST stays the new home after retiring the old copy"
  want "left4=caddy " "6 every declared container is gone from the old host, others untouched"
  want marker2=yes "6 .retired marker written on the old host"
  want mv2=1 "6 an old copy that stays present fails the ship"
  want "opts1=-o HostName=10.0.0.1 -o User=diego -o StrictHostKeyChecking=no -o IdentityFile=$W/key -o IdentitiesOnly=yes" "8 old host without an alias gets wg_ip, user and the deploy key"
  want "opts2=" "8 a host with an ssh alias gets no extra options"
  want opts2rc=0 "8 a host with an ssh alias needs no GHA config entry"
  want opts3=1 "8 a host without wg_ip in the GHA config is an error"
  want mv3=0 "8 retire of the old copy succeeds through that route"
  want route=yes "8 the retire step's ssh calls carry the route options"
  want mv4=1 "8 no ssh route to the old host fails the ship"
  want "left5=postlite-npm caddy " "8 nothing is touched without a route"
  want n1=0 "9 ssh retry warnings on stdout are not read as undeclared containers"
  want "left6=caddy " "9 the retire completes despite the warnings"
  want u1=1 "9 an unreachable host fails the retire"
  want "left7=postlite-npm caddy " "9 nothing is touched when the host is unreachable"
  # 7. ship, redeploy and rollout retire the old copy only after the health + cutover gates
  for verb in ship redeploy rollout; do
    local A; A="$(awk -v v="    $verb)" 'index($0, v) == 1 {p=1} p {print} p && /;;[[:space:]]*(#.*)?$/ {exit}' "$EN")"
    printf '%s\n' "$A" | tr '\n' ' ' | grep -Eq 'step_cutover_gate.*step_retire_moved_hosts' \
      || { echo "  FAIL 7 $verb does not retire a moved service's old copy after its gates"; bad=$((bad+1)); }
  done
  # 4. dispatch guard before the main case, deploying verbs routed, build-only verbs skipped
  local G; G="$(extract "$EN" '^if service_retired_on_host; then' '^case "\$\{1:-all\}" in')"
  printf '%s\n' "$G" | grep -Eq 'ship\|redeploy\|rollout\|compose\|up\|deploy\)' && printf '%s\n' "$G" | grep -q 'step_retire_from_host; exit' \
    || { echo "  FAIL 4 deploying verbs are not routed to step_retire_from_host before the main dispatch"; bad=$((bad+1)); }
  printf '%s\n' "$G" | grep -Eq 'ship-build\|docker\|push' || { echo "  FAIL 4 build-only verbs are not skipped on a retired host"; bad=$((bad+1)); }
  # 11. retired from its OWN deploy.host (the dispatch before main): a standby host is left alone, a live one is retired
  printf '{"vms":{"g":{"ssh_alias":"gcp-proxy","wg_role":"standby"}}}' > "$W/cfg-sb.json"
  printf '{"vms":{"g":{"ssh_alias":"gcp-proxy","wg_role":"hub"}}}' > "$W/cfg-live.json"
  extract "$EN" '^if service_retired_on_host; then' '^case "\$\{1:-all\}" in' > "$W/dispatch.sh"
  for c in sb live; do
    d="$( . "$W/fns.sh"; log() { :; }; step_retire_from_host() { echo dialled; }; DEPLOY_HOST=gcp-proxy SERVICE_NAME=s CONFIG="$W/build.json"
          RETIRE_CONFIG_JSON="$W/cfg-$c.json"; set -- ship; . "$W/dispatch.sh" )"
    [ "$d" = "$([ $c = live ] && echo dialled)" ] || { echo "  FAIL 11 retire from deploy.host, $c host: '$d'"; bad=$((bad+1)); }
  done
  # 5. reconcile skip
  grep -q "retired_hosts // \[\]) | index(\$vm) != null' \"\$bj\"" "$RC" && grep -A3 'index($vm) != null' "$RC" | grep -q continue \
    || { echo "  FAIL 5 ship-reconcile does not skip a service on a retired VM"; bad=$((bad+1)); }
  return $bad
}

echo "── real scripts"
run_checks "$S/cloud-ship-container-engine.sh" "$S/cloud-ship-reconcile.sh" "$S/cloud-ship-container-step-runtime.sh"
real=$?
[ "$real" -eq 0 ] && echo "  ok   all checks green" || { echo "FAIL: $real check(s) red on the real scripts"; exit 1; }

mut() { # mut <name> <file-key> <sed-expr>
  local M="$T/m"; rm -rf "$M"; mkdir -p "$M"
  cp "$S/cloud-ship-container-engine.sh" "$M/e"; cp "$S/cloud-ship-reconcile.sh" "$M/r"; cp "$S/cloud-ship-container-step-runtime.sh" "$M/t"
  sed -i "$3" "$M/$2"
  if run_checks "$M/e" "$M/r" "$M/t" >/dev/null; then echo "  FAIL mutation '$1' NOT caught"; weak=$((weak+1)); else echo "  ok   mutation '$1' caught"; fi
}
echo "── mutations"
weak=0
mut "guard removed"                 e 's/^if service_retired_on_host; then/if false; then/'
mut "standby deploy.host dialled"     e 's/if host_is_standby "\$DEPLOY_HOST"; then/if false; then/'
mut "no .retired marker"            e 's#date -Is > \\"$DEPLOY_PATH/.retired\\"#true#'
mut "no compose down"               e 's/_compose_remote "down --remove-orphans" ||/true ||/'
mut "foreign-container refusal dropped" e 's/if \[ -n "\$_rfh_foreign" \]; then/if false; then/'
mut "leftover check dropped"        e 's/\[ -z "\$_rfh_left" \] ||/true ||/'
mut "membership ignores the host"   e 's/index(\$h) != null/length >= 0/'
mut "ship not routed"               e 's/ship|redeploy|rollout|compose|up|deploy)/redeploy|rollout|compose|up|deploy)/'
mut "reconcile skip removed"        r 's/index(\$vm) != null/index("never") != null/'
mut "moved: old copy never retired" e 's/^    _rmh_hosts="\$(retired_other_hosts)"$/    _rmh_hosts=""/'
mut "moved: deploy host not excluded" e 's/| select(. != \$h)//'
mut "moved: failure swallowed"      e 's/|| { log_error "\$SERVICE_NAME is up on \$DEPLOY_HOST but could not be retired from \$_rmh_h"; return 1; }/|| true/'
mut "moved: ship arm skips it"      e '/^        CUTOVER_ARMED=""$/{n;/^        step_retire_moved_hosts$/d}'
# The rollout line also ends in step_image_gc since #2166/#2178, so the mutant removes the retire step from THAT line
# and keeps the gc: it must match the line as it is, or sed changes nothing and the mutant "survives" without being applied.
mut "moved: rollout skips it"       e 's/CUTOVER_ARMED=""; step_retire_moved_hosts; step_image_gc ;;/CUTOVER_ARMED=""; step_image_gc ;;/'
mut "moved: no ssh route options"   e 's/SSH_OPTS="\$SSH_OPTS \$_rmh_opts"; //'
mut "moved: route lookup ignored"   e 's/_rmh_opts="\$(retired_host_ssh_opts "\$_rmh_h")"/_rmh_opts=""/'
mut "route: alias check dropped"    e 's/then return 0; fi$/then :; fi/'
mut "route: no key"                 e 's/if \[ -f "\$_rho_k" \]; then/if false; then/'
mut "route: host key prompt"       e 's/ -o StrictHostKeyChecking=no'"'"' "\$_rho_ip"/'"'"' "$_rho_ip"/'
mut "route: first identity only"    e 's/awk .\$1=="identityfile"{print \$2}./awk '"'"'$1=="identityfile"{print $2; exit}'"'"'/'
mut "project list: noise counted"   e '/^    _rfh_inproj="\$(printf/d'
mut "project list: ssh failure ignored" e 's/if ! _rfh_inproj=/if false \&\& _rfh_inproj=/'

[ "$weak" -eq 0 ] || { echo "FAIL: $weak mutation(s) not caught"; exit 1; }
echo "PASS: retired_hosts behaves and every mutation turns the tester red"
