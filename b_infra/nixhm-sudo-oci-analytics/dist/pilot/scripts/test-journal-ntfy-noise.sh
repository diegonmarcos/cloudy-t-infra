#!/bin/sh

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : b_infra/nixhm-sudo-oci-analytics/src/pilot/scripts/test-journal-ntfy-noise.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-nix-homemanager-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# test-journal-ntfy-noise.sh (#2111): the journal -> ntfy forwarder under a planted storm.
# Runs the REAL scripts/journal-ntfy.sh with a fake journalctl (honours -p: err stream vs
# warning stream), a fake curl (records topic|priority|title) and a fake systemctl.
#   N1  1000 identical error lines from one unit           -> exactly 1 post
#   N2  systemd unit-file lint ("is marked ...", "Unknown key ... in section") at error
#       level -> alert_resolve at priority 2, never health_resources
#   N3  a real unit failure still posts to its routed topic at priority >= 4
#   N4  the same failure after the dedup window posts again with its repeat count
#   N5  the hourly cap holds posts beyond CAP_PER_HOUR, priority 5 is never held
#   N6  resolve: a failed unit that is healthy again gets one "<unit> resolved" post
#   N7  mutation: with the fingerprint dedup removed, the storm posts more than once
#   N8  a warning is not posted; a unit failure systemd logs at warning level is posted
#       as an error; mutants (warnings posted, failure dropped) must turn red
#   N9  sshd pre-auth client noise (kex_*, max auth attempts) goes to alert_resolve; MaxStartups,
#       auth-subsystem, bind and start errors stay alerts; mutants must turn red
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
SCRIPT="$HERE/journal-ntfy.sh"
fails=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fails=$((fails + 1)); }

run() {  # run <script> <fixture> [env...]  -> posts in $LAST_D/posts, bodies in $LAST_D/bodies
  _s="$1"; _fix="$2"; shift 2
  d=$(mktemp -d)
  mkdir -p "$d/bin"
  cat > "$d/bin/journalctl" <<EOF
#!/bin/sh
case "\$*" in
  *"4..4"*) sleep 1; grep '^W ' "$_fix" | cut -c3- ;;
  *) grep '^E ' "$_fix" | cut -c3- | while IFS= read -r l; do [ "\$l" = SLEEP ] && sleep 3 || printf '%s\\n' "\$l"; done ;;
esac
EOF
  cat > "$d/bin/curl" <<EOF
#!/bin/sh
url=""; title=""; prio=""
while [ \$# -gt 0 ]; do
  case "\$1" in
    -H) case "\$2" in Title:*) title="\${2#Title: }";; Priority:*) prio="\${2#Priority: }";; esac; shift ;;
    -d) printf '%s\n' "\$2" >> "$d/bodies" ; shift ;;
    http*) url="\$1" ;;
  esac
  shift
done
printf '%s|%s|%s\n' "\${url##*/}" "\$prio" "\$title" >> "$d/posts"
EOF
  cat > "$d/bin/systemctl" <<EOF
#!/bin/sh
case "\$*" in
  *LoadState*) echo loaded ;;
  *ActiveState*) echo inactive ;;
  *Result*) echo success ;;
esac
EOF
  chmod +x "$d/bin/"*
  sed "s#RATE_DIR=\"/tmp/journal-ntfy-rate\"#RATE_DIR=\"$d/rate\"#" "$_s" > "$d/j.sh"
  env PATH="$d/bin:$PATH" NTFY_WG_BASE=http://wg.test NTFY_BASE=http://pub.test "$@" sh "$d/j.sh" >/dev/null 2>&1 || true
  touch "$d/posts" "$d/bodies"
  LAST_D="$d"
}
posts() { cat "$LAST_D/posts"; }

T="Dec 14 04:00:00.000000"
fix=$(mktemp)

# N1 storm
: > "$fix"; i=0
while [ $i -lt 1000 ]; do echo "E $T systemd[1]: Failed to start foo-$i.service - Foo." | sed "s/foo-$i/foo/" >> "$fix"; i=$((i + 1)); done
run "$SCRIPT" "$fix"; n=$(posts | grep -c . || true)
[ "$n" = 1 ] && ok "N1 1000 identical error lines -> 1 post" || bad "N1 storm produced $n posts (want 1)"

# N7 mutation: remove the dedup `continue` and the storm must leak
sed '/echo "$first $((cnt + 1))" > "$fpf"/{n;s/continue/:/}' "$SCRIPT" > "$fix.mut"
grep -q 'echo "$first $((cnt + 1))" > "$fpf"' "$fix.mut" || bad "N7 mutation anchor missing"
run "$fix.mut" "$fix" RATE_SECONDS=0; n=$(posts | grep -c . || true)
[ "$n" -gt 1 ] && ok "N7 mutant without fingerprint dedup posts $n times (test bites)" || bad "N7 mutant still posts $n (test does not bite)"

# N2 + N3
cat > "$fix" <<EOF
E $T systemd[1]: Configuration file /etc/systemd/system/idle-shutdown.service is marked world-inaccessible. This has no effect as configuration data is accessible via APIs without restrictions. Proceeding anyway.
E $T systemd[1]: Configuration file /usr/lib/systemd/system/unified-monitoring-agent_restarter.service is marked executable. Please remove executable permission bits. Proceeding anyway.
E $T systemd[1]: /etc/systemd/system/workload.slice:2: Unknown key name 'Description' in section 'Slice', ignoring.
E $T systemd[1]: disk-watchdog.service: Main process exited, code=killed, status=15/TERM
E $T systemd[1]: Failed to start disk-watchdog.service - Disk usage watchdog.
EOF
run "$SCRIPT" "$fix"; out=$(posts)
lint=$(printf '%s\n' "$out" | grep -c '^alert_resolve|2|' || true)
[ "$lint" -ge 2 ] && ! printf '%s\n' "$out" | grep -q 'health_resources|.*idle-shutdown' \
  && ok "N2 unit-file lint -> alert_resolve priority 2 ($lint posts), not health_resources" || bad "N2 lint routing: $out"
printf '%s\n' "$out" | grep -q '^health_resources|4|\[.*\] disk-watchdog (err)$' \
  && ok "N3 real unit failure still posts health_resources priority 4" || bad "N3 failure not posted: $out"

# N4 repeat after the window
# (two lines inside a 2 s window are counted, the third after the window posts with the count)
cat > "$fix" <<EOF
E $T systemd[1]: Failed to start bar.service - Bar.
E $T systemd[1]: Failed to start bar.service - Bar.
E SLEEP
E $T systemd[1]: Failed to start bar.service - Bar.
EOF
run "$SCRIPT" "$fix" DEDUP_SECONDS=2 RATE_SECONDS=0; out=$(posts)
n=$(printf '%s\n' "$out" | grep -c . || true)
[ "$n" = 2 ] && grep -q 'repeated' "$LAST_D/bodies" 2>/dev/null && ok "N4 after the window the repeat posts again with a count" || bad "N4 window: $n posts"

# N5 hourly cap
: > "$fix"; i=0
while [ $i -lt 30 ]; do echo "E $T systemd[1]: Failed to start u$i.service - U." >> "$fix"; i=$((i + 1)); done
echo "E $T load-shedder[9]: emerg memory pressure, shedding" >> "$fix"
run "$SCRIPT" "$fix" CAP_PER_HOUR=5; out=$(posts)
n=$(printf '%s\n' "$out" | grep -c . || true)
printf '%s\n' "$out" | grep -q '|5|' && p5=1 || p5=0
[ "$n" = 6 ] && [ "$p5" = 1 ] && ok "N5 cap 5/h holds the rest, priority 5 still posts ($n posts)" || bad "N5 cap: $n posts, p5=$p5: $out"

# N6 resolve: the pipeline stays alive past one resolve interval; systemctl says healthy
printf 'E %s systemd[1]: Failed to start baz.service - Baz.\n' "$T" > "$fix"
run "$SCRIPT" "$fix"
cat > "$LAST_D/bin/journalctl" <<EOF
#!/bin/sh
case "\$*" in
  *"4..4"*) sleep 4 ;;
  *) grep '^E ' "$fix" | cut -c3-; sleep 4 ;;
esac
EOF
chmod +x "$LAST_D/bin/journalctl"
rm -rf "$LAST_D/rate"; : > "$LAST_D/posts"
env PATH="$LAST_D/bin:$PATH" NTFY_WG_BASE=http://wg.test NTFY_BASE=http://pub.test RESOLVE_INTERVAL=1 sh "$LAST_D/j.sh" >/dev/null 2>&1 || true
out=$(posts)
printf '%s\n' "$out" | grep -q '|2|\[.*\] baz resolved$' && [ ! -f "$LAST_D/rate/open/baz" ] \
  && ok "N6 failed unit healthy again -> one resolved post, condition closed" || bad "N6 resolve: $out"

# N8 errors only
cat > "$fix" <<EOF
W $T dockerd[7]: docker.service warning: retrying a pull
W $T systemd[1]: Configuration file /etc/systemd/system/x.service is marked executable. Please remove executable permission bits.
W $T kernel: something merely odd
W $T systemd[1]: lynis.service: Failed with result 'exit-code'.
E $T sshd[8]: error: kex_exchange_identification
EOF
errors_only() {  # errors_only <script>: only the failed unit and the error are posted
  run "$1" "$fix" RATE_SECONDS=0; out=$(posts)
  [ "$(printf '%s\n' "$out" | grep -c .)" = 2 ] \
    && printf '%s\n' "$out" | grep -q '^health_resources|4|\[.*\] lynis (err)$' \
    && printf '%s\n' "$out" | grep -q '^health_resources|4|\[.*\] unknown (err)$'
}
errors_only "$SCRIPT" && ok "N8 warnings not posted; failed unit and error are" || bad "N8 errors only: $out"
for m in 's/\*) continue ;;/*) : ;;/' 's/\*"Failed with result "\*|\*"start operation/*"start operation/'; do
  sed "$m" "$SCRIPT" > "$fix.mut"
  cmp -s "$SCRIPT" "$fix.mut" && bad "N8 mutation did not apply: $m"
  errors_only "$fix.mut" && bad "N8 mutant survived: $m" || ok "N8 mutant caught: $m"
done


rm -f "$fix" "$fix.mut"
# N9 sshd client noise leaves the alert channel (logs topic); real sshd errors stay alerts
nfix=$(mktemp)
{
  echo "E $T sshd[11]: error: kex_exchange_identification: read: Connection reset by peer"
  echo "E $T sshd-session[12]: error: kex_protocol_error: type 20 seq 2 [preauth]"
  echo "E $T sshd[13]: error: maximum authentication attempts exceeded for root from 203.0.113.7 port 1 ssh2 [preauth]"
  echo "E $T sshd[14]: error: beginning MaxStartups throttling"
  echo "E $T sshd[15]: error: AuthorizedKeysCommand /usr/bin/x failed, status 1"
  echo "E $T sshd[16]: error: Bind to port 22 on 0.0.0.0 failed: Address already in use."
  echo "E $T systemd[1]: Failed to start ssh.service - OpenBSD Secure Shell server."
} > "$nfix"
sshd_noise() {  # sshd_noise <script>: 3 noise lines to logs, 4 real errors stay alerts
  run "$1" "$nfix" RATE_SECONDS=0; out=$(posts)
  [ "$(printf '%s\n' "$out" | grep -c '^alert_resolve|2|')" = 3 ] \
    && [ "$(printf '%s\n' "$out" | grep -cE '^health_(resources|mesh)\|4\|')" = 4 ] \
    && [ "$(printf '%s\n' "$out" | grep -c .)" = 7 ]
}
sshd_noise "$SCRIPT" && ok "N9 sshd client noise -> alert_resolve; throttling, auth, bind and start errors stay alerts" || bad "N9 sshd noise: $out"
# mutant 1: the kex_exchange rule never matches; mutant 2: every sshd error counts as noise
for m in 's/]: error: kex_exchange_identification: /]: never: /' 's/]: error: kex_protocol_error: /]: error: /'; do
  sed "$m" "$SCRIPT" > "$nfix.mut"
  cmp -s "$SCRIPT" "$nfix.mut" && bad "N9 mutation did not apply: $m"
  sshd_noise "$nfix.mut" && bad "N9 mutant survived: $m" || ok "N9 mutant caught: $m"
done

[ "$fails" = 0 ] && echo "PASS test-journal-ntfy-noise" || { echo "FAILED $fails"; exit 1; }
