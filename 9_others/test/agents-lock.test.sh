#!/usr/bin/env bash
# build.sh purges and re-emits dist: two runs in one clone corrupt each other, so it holds the clone's agents.lock. flock; no network.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LIB="$ROOT/9_others/src/agents-lock.sh"
FAILURES=0
ok()   { printf 'ok     %s\n' "$1"; }
fail() { printf 'FAIL   %s\n' "$1"; FAILURES=$((FAILURES + 1)); }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/a/.git" "$T/b/.git"
# a stand-in run: lock, mark start, work, mark end. $@ = repos in the order given
printf '%s\n' '. "$LIB"' 'agents_lock "$@" || exit 1' 'echo start >> "$LOG"; sleep 1; echo end >> "$LOG"' > "$T/run.sh"
export LIB LOG="$T/log"
timeout 30 bash "$T/run.sh" "$T/a" "$T/b" & one=$!; timeout 30 bash "$T/run.sh" "$T/b" "$T/a" & two=$!
wait "$one"; r1=$?; wait "$two"; r2=$?
{ [ "$r1$r2" = 00 ] && [ "$(tr '\n' ' ' < "$LOG")" = "start end start end " ]; } && ok "two concurrent runs serialise, whatever order they name the repos in (no deadlock)" || fail "rc=$r1/$r2 $(tr '\n' ' ' < "$LOG")"
: > "$LOG"
LOCK_WAIT=5 timeout 20 flock "$T/a/.git/agents.lock" bash "$T/run.sh" "$T/a" "$T/b"; rc=$?
{ [ "$rc" -eq 0 ] && [ "$(wc -l < "$LOG")" -eq 2 ]; } && ok "a caller holding one of the locks is not asked for it again" || fail "nested flock: rc=$rc"
: > "$LOG"
flock "$T/b/.git/agents.lock" sleep 4 & sleep 1
LOCK_WAIT=1 bash "$T/run.sh" "$T/a" "$T/b" 2>/dev/null; rc=$?; wait
{ [ "$rc" -ne 0 ] && [ ! -s "$LOG" ]; } && ok "one lock held elsewhere past the wait fails the run before any work" || fail "ran without a lock: rc=$rc"
B="$ROOT/9_others/build.sh"
l="$(grep -n 'agents_lock "' "$B" | head -1 | cut -d: -f1)"; p="$(grep -n '^do_build()' "$B" | cut -d: -f1)"
{ [ -n "$l" ] && [ "$l" -lt "$p" ]; } && ok "build.sh takes the lock before any phase" || fail "build.sh does not take the lock before its phases"
[ "$FAILURES" -eq 0 ] || exit 1
echo "all ok"
