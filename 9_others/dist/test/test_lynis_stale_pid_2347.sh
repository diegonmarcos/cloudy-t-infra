#!/bin/sh

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_lynis_stale_pid_2347.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2347: a stale lynis PID file no longer fails every daily run; a live lynis keeps its file.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"
M="$ROOT/b_infra/_shared/vm-pilot/src/modules"; S="$M/security/lynis-stale-pid.sh"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0; ok(){ echo "  ok   $1"; }; bad(){ echo "  FAIL $1"; fail=1; }
run() { # $1 = script, $2 = cmdline of pid 42 ("" = no such process) -> "kept" or "removed"
  rm -rf "$T/proc"; mkdir -p "$T/proc"
  [ -n "$2" ] && { mkdir -p "$T/proc/42"; printf '%s\0' $2 > "$T/proc/42/cmdline"; }
  echo 42 > "$T/pid"
  LSP_PIDFILE="$T/pid" LSP_PROC="$T/proc" sh "$1" >/dev/null 2>&1 || { echo error; return; }
  [ -f "$T/pid" ] && echo kept || echo removed
}
good() { [ "$(run "$1" "")" = removed ] && [ "$(run "$1" "/usr/bin/sleep 9")" = removed ] && [ "$(run "$1" "/bin/sh /usr/sbin/lynis audit system")" = kept ]; }
good "$S" && ok "stale file removed, live lynis kept" || bad "stale-pid behaviour"
for m in 's/grep -q lynis/grep -q ./' 's/^rm -f .*/:/'; do
  sed "$m" "$S" > "$T/mut.sh"
  if good "$T/mut.sh"; then bad "mutant survived: $m"; else ok "mutant caught: $m"; fi
done
grep -q 'ExecStartPre=/opt/scripts/lynis-stale-pid.sh' "$M/security/lynis.nix" && grep -q './security/lynis.nix' "$M/default.nix" \
  && ok "drop-in wired and module imported" || bad "module not wired"
# #2448: under the unit's PATH the tool lynis picks for stat must be the host's.
# The nix profile holds a BusyBox-like stat (no --format). lynis takes the first
# hit on PATH, then TIME-3185 does arithmetic on `stat -L --format %Y`.
R="$T/root"; PROF=/home/u/.nix-profile; NIXDEF=/nix/var/nix/profiles/default
mkdir -p "$R/usr/bin" "$R$PROF/bin"
printf '#!/bin/sh\nexec %s "$@"\n' "$(command -v stat)" > "$R/usr/bin/stat"
printf '#!/bin/sh\ncase "$*" in *--format*) echo "stat: unrecognized option" >&2; exit 1;; esac\n' > "$R$PROF/bin/stat"
chmod +x "$R/usr/bin/stat" "$R$PROF/bin/stat"
MANAGER="$PROF/bin:$NIXDEF/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
unit_path() { # $1 = lynis.nix; a drop-in without PATH inherits the manager's
  p=$(sed -n 's/^ *Environment=PATH=//p' "$1" | sed "s#\${config.home.profileDirectory}#$PROF#g")
  echo "${p:-$MANAGER}"
}
time_test() { # $1 = lynis.nix -> 0 when TIME-3185's arithmetic succeeds
  bin=""; IFS=:; for d in $(unit_path "$1"); do [ -z "$bin" ] && [ -x "$R$d/stat" ] && bin="$R$d/stat"; done; unset IFS
  sh -c 'echo $(( $(date +%s) - $("$1" -L --format %Y "$2") ))' sh "$bin" "$S" >/dev/null 2>&1
}
time_test "$M/security/lynis.nix" && ok "time test runs with the unit PATH" || bad "lynis picks a stat without --format"
case ":$(unit_path "$M/security/lynis.nix"):" in
  *":$PROF/bin:"*) ok "nix profile still inventoried";; *) bad "nix profile dropped from the audit PATH";; esac
for m in '/^ *Environment=PATH=/d' "s#^\( *Environment=PATH=\).*#\\1$MANAGER#"; do
  sed "$m" "$M/security/lynis.nix" > "$T/mut.nix"
  if time_test "$T/mut.nix"; then bad "mutant survived: broken PATH ($m)"; else ok "mutant caught: broken PATH"; fi
done
[ "$fail" -eq 0 ] && echo PASS || echo FAILED
exit "$fail"
