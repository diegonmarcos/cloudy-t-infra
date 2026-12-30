#!/bin/bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_ship_host_lock.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2304: deploys to one host never overlap, and a compose refused by an in-progress removal is waited out and
# retried. Drives the REAL cloud-ship-host-lock.sh (ssh is a stub that runs the remote command here, with the real
# flock) and the REAL ship_up_lib (docker is a stub). Each mutant removes one protection and must turn its case red.
set -u
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
LOCKLIB="$ROOT/1_cicd/src/scripts/cloud-ship-host-lock.sh"
COMPOSE="$ROOT/1_cicd/src/scripts/cloud-ship-container-step-deploy-compose.sh"
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
pass=0; fail=0
ck() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "  ok   $1"; else fail=$((fail+1)); echo "  FAIL $1 (want '$3', got '$2')"; fi; }

mkdir -p "$W/bin"
# the host is this machine; its lock file is private to the case
cat > "$W/bin/ssh" <<'STUB'
#!/bin/sh
for last; do :; done
exec sh -c "$(printf '%s' "$last" | sed "s#/tmp/ship-host-deploy.lock#$HOSTLOCK#")"
STUB
cat > "$W/bin/docker" <<'STUB'
#!/bin/sh
case "$1" in
  inspect) n=$(cat "$FIX/gone"); [ "$n" -gt 0 ] || exit 1; echo $((n-1)) > "$FIX/gone"; exit 0 ;;
  compose)
    n=$(( $(cat "$FIX/ups") + 1 )); echo "$n" > "$FIX/ups"
    [ "$n" -gt "$(cat "$FIX/refuse")" ] && { echo " Container app  Started"; exit 0; }
    echo "Error response from daemon: $(cat "$FIX/msg")"; exit 1 ;;
esac
STUB
# The VMs' flock is busybox's (first on PATH on oci-apps): -s -x -u -n only. Anything else prints usage, as there.
# What it accepts is run by the real flock, so the locks in these cases are real.
REAL_FLOCK=$(command -v flock)
cat > "$W/bin/flock" <<STUB
#!/bin/sh
case "\$1" in -[sxun]) ;; -*) echo "flock: invalid option" >&2; printf 'Usage: flock [-sxun] FD | { FILE [-c] PROG ARGS }\n\t-n\tFail rather than wait\n' >&2; exit 1 ;; esac
exec "$REAL_FLOCK" "\$@"
STUB
chmod +x "$W/bin/"*

# two deploys of one host; the second starts while the first holds it -> "a-in a-out b-in b-out"
lanes() { # <lock lib>
  : > "$W/order"; rm -f "$W/a-in"
  deploy() { PATH="$W/bin:$PATH" HOSTLOCK="$W/host.lock" SHIP_LOCK_POLL=0.1 SHIP_LOCK_RETRY=0.2 bash -ec '
    . "$1"; ship_host_lock vm 20 30 >/dev/null || exit 1
    echo "$2-in" >> "$3/order"; : > "$3/$2-in"; sleep 1; echo "$2-out" >> "$3/order"; ship_host_unlock' _ "$1" "$2" "$W"; }
  deploy "$1" a & local pa=$!
  for _ in $(seq 100); do [ -f "$W/a-in" ] && break; sleep 0.1; done
  deploy "$1" b; wait "$pa"
  tr '\n' ' ' < "$W/order" | sed 's/ $//'
}
echo "── one deploy per host ──"
ck "the second deploy waits for the first" "$(lanes "$LOCKLIB")" "a-in a-out b-in b-out"
sed 's/flock -n \/tmp\/ship-host-deploy.lock //' "$LOCKLIB" > "$W/nolock.sh"
ck "mutant without flock is seen (they overlap)" "$(lanes "$W/nolock.sh")" "a-in b-in a-out b-out"

# <lock lib> <how long another holds it> <wait> -> exit code of the caller, run like the workflow step (bash -e)
take() {
  PATH="$W/bin:$PATH" HOSTLOCK="$W/host.lock" SHIP_LOCK_POLL=0.1 SHIP_LOCK_RETRY=0.2 bash -c '
    [ "$3" = 0 ] || { "$4" "$HOSTLOCK" sleep "$3" & sleep 0.3; }
    rc=0; bash -ec ". \"$1\"; ship_host_lock vm $2 30" >"$5" 2>&1 || rc=$?; echo "$rc"; wait' _ "$1" "$3" "$2" "$REAL_FLOCK" "$W/take.log"
}
ck "a free lock is taken with the VM's flock" "$(take "$LOCKLIB" 0 5)" "0"
ck "a lock busy for a while is waited for" "$(take "$LOCKLIB" 2 20)" "0"
ck "a lock that stays busy refuses the deploy" "$(take "$LOCKLIB" 4 1)" "1"
ck "and says another deploy holds it" "$(grep -c 'another deploy still holds it' "$W/take.log")" "1"
sed 's/flock -n \/tmp/flock -w 5 \/tmp/' "$LOCKLIB" > "$W/w.sh"
ck "mutant with flock -w is seen" "$(take "$W/w.sh" 0 20)" "1"
ck "a flock fault fails at once and is named" "$(grep -c 'ssh/flock failed' "$W/take.log")" "1"
freed=$(PATH="$W/bin:$PATH" HOSTLOCK="$W/host.lock" SHIP_LOCK_POLL=0.1 bash -c '. "$1"; ship_host_lock vm 5 30 >/dev/null; exit 3' _ "$LOCKLIB"
  sleep 1; "$REAL_FLOCK" -n "$W/host.lock" echo free)
ck "a deploy that dies frees the lock" "$freed" "free"

# the per-stack lock in the compose payload, under sh with set -e like the custom path
stack() { # <compose step script> <how long another holds it> -> exit code
  sed -n "/^ship_up_lib() {/,/^SHIP_UP_LIB$/p" "$1" | sed '1,2d;$d' > "$W/stack.sh"
  mkdir -p "$W/app"; rm -f "$W/ship-compose-app.lock"
  [ "$2" = 0 ] || { "$REAL_FLOCK" "$W/ship-compose-app.lock" sleep "$2" & sleep 0.3; }
  (cd "$W/app" && PATH="$W/bin:$PATH" SHIP_LOCK_DIR="$W" SHIP_STACK_WAIT=5 sh -c 'set -e; . "$1"; _ship_stack_lock' _ "$W/stack.sh" >/dev/null 2>&1); echo $?
  wait
}
ck "the stack lock is taken with the VM's flock" "$(stack "$COMPOSE" 0)" "0"
ck "a busy stack is waited for" "$(stack "$COMPOSE" 2)" "0"
ck "a stack that stays busy refuses" "$(stack "$COMPOSE" 9)" "1"
sed 's/until flock -n 9; do/until flock -w 5 9; do/' "$COMPOSE" > "$W/wstack.sh"
ck "mutant with flock -w on the stack is seen" "$(SHIP_STACK_WAIT=5 stack "$W/wstack.sh" 0)" "1"

# the workflow takes the lock before it starts the builder, in the deploy job
for y in "$ROOT/1_cicd/src/cicd/ship.yml" "$ROOT/.github/workflows/ship.yml"; do
  got=$(awk '/^  deploy:/{d=1} /^  collect-traces:/{d=0} d && /ship_host_lock "\$SSH_ALIAS"/{l=NR} d && /docker compose -f \/tmp\/cloud-builder-compose.yaml run/{r=NR} END{print (l && r && l<r) ? "locked" : "unlocked"}' "$y")
  ck "${y#"$ROOT"/}: the deploy job locks the host before the builder" "$got" "locked"
done

echo "── in-progress removal ──"
up() { # <compose step script> <refusals> <message> -> "<rc> <compose runs>"
  local F="$W/fix"; rm -rf "$F"; mkdir -p "$F"
  echo 0 > "$F/ups"; echo 2 > "$F/gone"; echo "$2" > "$F/refuse"; echo "$3" > "$F/msg"
  sed -n "/^ship_up_lib() {/,/^SHIP_UP_LIB$/p" "$1" | sed '1,2d;$d' > "$F/lib.sh"
  PATH="$W/bin:$PATH" FIX="$F" SHIP_RETRY_SLEEP=0 sh -c 'set -e; . "$1"; rc=0; _dc_retry docker compose up -d >/dev/null || rc=$?; echo "$rc"' _ "$F/lib.sh" | tr '\n' ' '
  cat "$F/ups"
}
M="removal of container 75c72c2f3c3a is already in progress"
ck "one refusal is waited out and retried" "$(up "$COMPOSE" 1 "$M")" "0 2"
ck "a removal that never ends fails after 3 attempts" "$(up "$COMPOSE" 9 "$M")" "1 3"
ck "any other error is not retried" "$(up "$COMPOSE" 9 "port is already allocated")" "1 1"
sed 's/\[ "$_dr_n" -lt 3 \] || break/break/' "$COMPOSE" > "$W/noretry.sh"
ck "mutant without the retry is seen" "$(up "$W/noretry.sh" 1 "$M")" "1 1"
ck "every compose up in the deploy payload goes through the retry" \
   "$(grep -cE '^[^#]*(\$_DC|\$_su_dc|ENV_FILE_FLAG) up -d' "$COMPOSE" | tr -d ' ')" "$(grep -cE '^[^#]*_dc_retry [^#]* up -d' "$COMPOSE" | tr -d ' ')"

echo "pass=$pass fail=$fail"
[ "$fail" = 0 ]
