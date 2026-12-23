#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/agents-lock.test.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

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
flock -o "$T/b/.git/agents.lock" sleep 60 & holder=$!   # -o: killing flock releases it
while flock -n "$T/b/.git/agents.lock" true; do sleep 0.1; done   # until the holder really holds it
LOCK_WAIT=1 bash "$T/run.sh" "$T/a" "$T/b" 2>/dev/null; rc=$?; kill "$holder"; wait
{ [ "$rc" -ne 0 ] && [ ! -s "$LOG" ]; } && ok "one lock held elsewhere past the wait fails the run before any work" || fail "ran without a lock: rc=$rc"
B="$ROOT/9_others/build.sh"
grep -q '^    \*) \[ "${AGENTS_LOCK_HELD:-}" = 1 \] || agents_lock "$REPO_ROOT"' "$B" && ok "build.sh does not wait for a lock its caller says it holds (AGENTS_LOCK_HELD=1)" || fail "build.sh ignores AGENTS_LOCK_HELD=1"
l="$(grep -n 'agents_lock "' "$B" | head -1 | cut -d: -f1)"; p="$(grep -n '^do_build()' "$B" | cut -d: -f1)"
{ [ -n "$l" ] && [ "$l" -lt "$p" ]; } && ok "build.sh takes the lock before any phase" || fail "build.sh does not take the lock before its phases"
[ "$FAILURES" -eq 0 ] || exit 1
echo "all ok"
