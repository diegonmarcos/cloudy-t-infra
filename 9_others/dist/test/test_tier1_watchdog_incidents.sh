#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_tier1_watchdog_incidents.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# Test (#2184): tier1-watchdog posts only real incidents, once.
#
# 2026-12-18: health_resources carried ~90 'Tier-1 restart / CIRCUIT OPEN'
# posts in 90 minutes (stalwart declared on the wrong VM, a deploy recreate
# that paged). Rules proven here, each with its opposite:
#   real error  : a container that stays down pages exactly ONE circuit-open
#                 message, no per-attempt posts, a re-page only after
#                 tier1_repage_secs, one resolved post when it is back
#   noise       : a recreate shorter than the grace window posts nothing
#   config      : a declared container that does not exist posts one config
#                 warning, never restarts, never pages
#   deploy hold : a fresh hold marker silences it, a stale marker does not
# Renders the script from tier1-apps.nix and drives the real loop with stub
# docker/systemctl/curl/sleep/date on a scripted timeline (30 s per tick).
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
NIX="${TIER1_NIX:-$ROOT/b_infra/_shared/vm-pilot/src/modules/protection/tier1-apps.nix}"
WORK=$(mktemp -d); [ -n "${KEEP:-}" ] || trap 'rm -rf "$WORK"' EXIT; [ -z "${KEEP:-}" ] || echo "work=$WORK" >&2
export W="$WORK"
pass=0; fail=0
check(){ if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "  ok   $1"; else fail=$((fail+1)); echo "  FAIL $1 (expected '$3', got '$2')"; fi; }

awk '/tier1-watchdog.sh" = \{/{f=1} f&&/text = '"''"'/{g=1;next} g&&/^    '"''"';/{exit} g' "$NIX" \
  | sed "s/''\\\${/\${/g" > "$WORK/wd.raw"
bash -n "$WORK/wd.raw" || { echo "FAIL: rendered watchdog does not parse"; exit 1; }
mkdir -p "$WORK/bin"
cat > "$WORK/bin/docker" <<'STUB'
#!/usr/bin/env bash
T=$(cat "$W/tick"); S=$(cut -c$((T+1)) "$W/scn"); [ -n "$S" ] || S=U
echo "docker $*" >> "$W/calls"
if [ "$1" = inspect ]; then
  case "$2" in
    --format) case "$S" in U) echo true; exit 0;; D) echo false; exit 0;; *) exit 1;; esac ;;
    -f) echo ""; exit 0 ;;
    *) [ "$S" = A ] && exit 1; exit 0 ;;
  esac
fi
exit 0
STUB
printf '#!/usr/bin/env bash\nexit 0\n' > "$WORK/bin/systemctl"
printf '#!/usr/bin/env bash\nexit 0\n' > "$WORK/bin/logger"
cat > "$WORK/bin/curl" <<'STUB'
#!/usr/bin/env bash
t=""; while [ $# -gt 0 ]; do case "$1" in -H) case "$2" in Title:*) t="$2";; esac; shift;; esac; shift; done
echo "$t" >> "$W/posts"; exit 0
STUB
cat > "$WORK/bin/sleep" <<'STUB'
#!/usr/bin/env bash
T=$(cat "$W/tick"); T=$((T+1)); echo "$T" > "$W/tick"
[ "$T" -ge "$(wc -c < "$W/scn")" ] && kill -TERM "$PPID"
exit 0
STUB
printf '#!/usr/bin/env bash\necho $((1000000 + $(cat "$W/tick") * 30))\n' > "$WORK/bin/date"
printf '#!/usr/bin/env bash\ncat "$3"\n' > "$WORK/bin/stat"
chmod +x "$WORK"/bin/*

# run SCENARIO REPAGE HOLD_EPOCH(or -)
run(){
  rm -f "$WORK/hold"; : > "$WORK/posts"; : > "$WORK/calls"
  echo 0 > "$WORK/tick"; printf '%s' "$1" > "$WORK/scn"
  [ "$3" != - ] && echo "$3" > "$WORK/hold"
  sed -E \
    -e 's|^ *TIER1=.*|TIER1="svc"|' -e 's|^ *MAX_RESTARTS=.*|MAX_RESTARTS=3|' \
    -e 's|^ *CHECK_INTERVAL=.*|CHECK_INTERVAL=30|' -e 's|^ *GRACE_CHECKS=.*|GRACE_CHECKS=4|' \
    -e "s|^ *REPAGE_SECS=.*|REPAGE_SECS=$2|" -e "s|^ *HOLD_FILE=.*|HOLD_FILE=\"$WORK/hold\"|" \
    -e 's|^ *HOLD_MAX=.*|HOLD_MAX=600|' -e 's|^ *RESET_WINDOW=.*|RESET_WINDOW=300|' \
    -e 's|^ *NTFY_TOPIC=.*|NTFY_TOPIC="t"|' "$WORK/wd.raw" > "$WORK/wd.sh"
  PATH="$WORK/bin:$PATH" timeout 60 bash "$WORK/wd.sh" >/dev/null 2>&1
}
n(){ grep -c -- "$1" "$WORK/posts"; }
LONG="UDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDD"

echo "== noise: a 90 s recreate (3 down checks, grace 4)"
run "UUDDDUUUUU" 21600 -
check "recreate posts nothing" "$(wc -l < "$WORK/posts")" 0
check "recreate attempts no restart" "$(grep -c 'docker start' "$WORK/calls")" 0

echo "== real error: stays down for 20 minutes"
run "$LONG" 21600 -
check "exactly one CIRCUIT OPEN page" "$(n 'CIRCUIT OPEN')" 1
check "no per-attempt post" "$(n 'Tier-1 restart')" 0
check "it did try to restart" "$([ "$(grep -c 'docker start' "$WORK/calls")" -ge 3 ] && echo yes)" yes
check "no resolved post while down" "$(n 'resolved')" 0

echo "== real error then recovery"
run "UDDDDDDDDDDDDUUUUUUU" 21600 -
check "one page" "$(n 'CIRCUIT OPEN')" 1
check "one resolved post" "$(n 'resolved')" 1

echo "== recovery before the circuit opens: self-healed, no page"
run "UDDDDDUUUUUU" 21600 -
check "no page for a self-healed transient" "$(n 'CIRCUIT OPEN')" 0
check "no resolved without a page" "$(n 'resolved')" 0

echo "== re-page only after tier1_repage_secs"
run "$LONG" 60 -
check "repage 60 s: more than one page" "$([ "$(n 'CIRCUIT OPEN')" -ge 2 ] && echo yes)" yes

echo "== config: declared but no such container"
run "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA" 21600 -
check "no page" "$(n 'CIRCUIT OPEN')" 0
check "no restart" "$(grep -c 'docker start' "$WORK/calls")" 0
check "one config warning" "$(n 'Tier-1 config')" 1

echo "== deploy hold marker"
run "UDDDDDDDDDDDDDDD" 21600 1000000
check "fresh marker silences the watchdog (inside the 10 min grace)" "$(wc -l < "$WORK/posts")" 0
run "$LONG" 21600 1000000
check "the grace expires: a 20 min outage still pages once" "$(n 'CIRCUIT OPEN')" 1
run "$LONG" 21600 990000
check "stale marker does not hide a real outage" "$(n 'CIRCUIT OPEN')" 1

echo "pass=$pass fail=$fail"; [ "$fail" -eq 0 ]
