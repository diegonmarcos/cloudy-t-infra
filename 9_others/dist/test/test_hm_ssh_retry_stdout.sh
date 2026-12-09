#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_hm_ssh_retry_stdout.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# Test: the home-manager engine's ssh transport retry never writes into the
# caller's captured stdout.
#
# Incident 2026-12-09, home-manager run 48262384974 (vm=gcp-proxy): the
# pre-flight free-space probe FREE_KB=$(ssh_vm "df ...") hit one dropped
# transport (exit 255); _ssh_retry logged its banner through log(), which
# prints to stdout, so FREE_KB held "[08:39:30] ssh transport to gcp-proxy
# dropped (255) — retry 1/3 in 10s" plus the number and the step died with
# "FATAL: unparseable df output".
#
# Extracts _ssh_retry from the engine and drives it with a fake command that
# drops the transport once, then prints a number:
#   1. the captured stdout is exactly the number (the df parser accepts it)
#   2. the retry banner still reaches the log (stderr and the build log)
#   3. a permanent 255 returns 255 and its final banner is not on stdout
#   4. a non-255 exit is returned as-is without a retry
#   5. mutation: the banner back on stdout pollutes the capture (caught)
set -u

REPO_ROOT="$(_d="$(cd "$(dirname "$0")" && pwd)"; while [ "$_d" != "/" ] && [ ! -e "$_d/.git" ]; do _d="$(dirname "$_d")"; done; printf '%s' "$_d")"
ENGINE="$REPO_ROOT/1_cicd/src/scripts/cloud-ship-nix-homemanager-engine.sh"
[ -f "$ENGINE" ] || { echo "::error::$ENGINE not found"; exit 1; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/hm-ssh-retry-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }

# The function, verbatim from the engine (from its first line to the closing brace).
sed -n '/^_ssh_retry() {$/,/^}$/p' "$ENGINE" > "$WORK/retry.sh"
grep -q '^_ssh_retry() {$' "$WORK/retry.sh" || { echo "::error::_ssh_retry not found in the engine"; exit 1; }

run_case() { # <function file> <mode>  -> prints "STDOUT=<captured>" and writes stderr to $WORK/err
  bash -c '
    BUILD_LOG_FILE="$WORK/build.log"; DEPLOY_HOST=gcp-proxy; _SSH_RETRY_ATTEMPTS=4
    log() { _msg="[$(date +%H:%M:%S)] $1"; printf "%s\n" "$_msg"; printf "%s\n" "$_msg" >> "$BUILD_LOG_FILE"; }
    sleep() { :; }
    . "$1"
    : > "$WORK/calls"
    fake() {
      echo x >> "$WORK/calls"; n=$(wc -l < "$WORK/calls")
      case "$MODE" in
        once)   [ "$n" -eq 1 ] && return 255; echo 9619780 ;;
        always) return 255 ;;
        remote) return 3 ;;
      esac
    }
    v=$(_ssh_retry fake); rc=$?
    printf "STDOUT=%s|RC=%s|CALLS=%s\n" "$v" "$rc" "$(wc -l < "$WORK/calls" | tr -d " ")"
  ' _ "$1" 2>"$WORK/err"
}
export WORK

: > "$WORK/build.log"
out=$(MODE=once run_case "$WORK/retry.sh")
v=${out#STDOUT=}; v=${v%%|*}
[ "$v" = "9619780" ] && ok "1 one dropped transport, then success: the captured value is exactly the number" \
                      || bad "1 captured value polluted: '$v'"
case "$v" in ''|*[!0-9]*) bad "1b the pre-flight df parser would refuse '$v'";; *) ok "1b the pre-flight df parser accepts it";; esac
grep -q "ssh transport to gcp-proxy dropped (255) — retry 1/3" "$WORK/err" && ok "2 the retry banner is on stderr" || bad "2 retry banner missing from stderr"
grep -q "dropped (255) — retry 1/3" "$WORK/build.log" && ok "2b the retry banner is in the build log" || bad "2b retry banner missing from the build log"

out=$(MODE=always run_case "$WORK/retry.sh")
v=${out#STDOUT=}; v=${v%%|*}; rc=${out#*RC=}; rc=${rc%%|*}
[ "$rc" = "255" ] && [ -z "$v" ] && grep -q "failed (255) after 4 attempts" "$WORK/err" \
  && ok "3 a permanent drop returns 255, nothing on stdout, final banner on stderr" || bad "3 permanent drop: rc=$rc stdout='$v'"

out=$(MODE=remote run_case "$WORK/retry.sh")
rc=${out#*RC=}; rc=${rc%%|*}; calls=${out##*CALLS=}
[ "$rc" = "3" ] && [ "$calls" = "1" ] && ok "4 a remote exit 3 is returned as-is, no retry" || bad "4 remote exit: rc=$rc calls=$calls"

# 5. Mutation: banners back on stdout (the pre-fix engine) must pollute the capture.
sed 's/ >&2; return 255; }/; return 255; }/; s/ in \$((10\*_t))s" >&2$/ in $((10*_t))s"/' "$WORK/retry.sh" > "$WORK/mut.sh"
if cmp -s "$WORK/retry.sh" "$WORK/mut.sh"; then
  bad "5 mutation did not apply"
else
  out=$(MODE=once run_case "$WORK/mut.sh")
  v=${out#STDOUT=}; v=${v%%|*}
  [ "$v" != "9619780" ] && ok "5 mutation (banner on stdout) pollutes the capture and is caught" || bad "5 mutation survived"
fi

exit $fail
