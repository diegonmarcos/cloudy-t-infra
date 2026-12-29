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
chmod +x "$W/bin/"*

# two deploys of one host; the second starts while the first holds it -> "a-in a-out b-in b-out"
lanes() { # <lock lib>
  : > "$W/order"; rm -f "$W/a-in"
  deploy() { PATH="$W/bin:$PATH" HOSTLOCK="$W/host.lock" SHIP_LOCK_POLL=0.1 bash -c '
    . "$1"; ship_host_lock vm 20 30 >/dev/null || exit 1
    echo "$2-in" >> "$3/order"; : > "$3/$2-in"; sleep 1; echo "$2-out" >> "$3/order"; ship_host_unlock' _ "$1" "$2" "$W"; }
  deploy "$1" a & local pa=$!
  for _ in $(seq 100); do [ -f "$W/a-in" ] && break; sleep 0.1; done
  deploy "$1" b; wait "$pa"
  tr '\n' ' ' < "$W/order" | sed 's/ $//'
}
echo "── one deploy per host ──"
ck "the second deploy waits for the first" "$(lanes "$LOCKLIB")" "a-in a-out b-in b-out"
sed 's/flock -w $wait \/tmp\/ship-host-deploy.lock //' "$LOCKLIB" > "$W/nolock.sh"
ck "mutant without flock is seen (they overlap)" "$(lanes "$W/nolock.sh")" "a-in b-in a-out b-out"

busy=$(PATH="$W/bin:$PATH" HOSTLOCK="$W/host.lock" SHIP_LOCK_POLL=0.1 bash -c '
  flock "$HOSTLOCK" sleep 4 & sleep 0.5; . "$1"; ship_host_lock vm 1 30 >/dev/null 2>&1; echo $?; wait' _ "$LOCKLIB")
ck "a lock that stays busy refuses the deploy" "$busy" "1"
freed=$(PATH="$W/bin:$PATH" HOSTLOCK="$W/host.lock" SHIP_LOCK_POLL=0.1 bash -c '. "$1"; ship_host_lock vm 5 30 >/dev/null; exit 3' _ "$LOCKLIB"
  flock -w 5 "$W/host.lock" echo free)
ck "a deploy that dies frees the lock" "$freed" "free"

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
