#!/bin/sh

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : b_infra/nixhm-sudo-oci-analytics/src/pilot/protection/test-disk-watchdog-hang-and-bands.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-nix-homemanager-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# test-disk-watchdog-hang-and-bands.sh (#2113, #2117 P3)
# Renders disk-watchdog.sh out of watchdog.nix (Nix '' escapes undone, interpolations
# replaced) and runs it against fake df/docker/curl/journalctl/nix tools.
#   H1  a planted hang in `docker system df` (sleeps 300 s) does not hold the run:
#       the script finishes well inside the unit's start timeout
#   H2  the unit declares TimeoutStartSec >= 20 min, Nice and an IO class, and the
#       activation removes the hand-made 90 s override drop-in
#   B1  three runs at 87% post once (entered WARN), not three times
#   B2  climbing to 91% posts again (entered CRIT)
#   B3  dropping to 80% posts one "resolved", the next run at 80% posts nothing
#   B4  mutation: with the band check removed, three runs at 87% post three times
#   J1  at >=85% the janitor is called at the path its image really has (/app, the
#       image-wrapper entrypoint in disk-janitor/build.json), with --aggressive
#   J2  mutation: the old /usr/local/bin path is caught
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
SRC="$HERE/watchdog.nix"
fails=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fails=$((fails + 1)); }
W=$(mktemp -d)

render() {  # render <nix file> <out>
  python3 - "$1" "$2" <<'PY'
import sys, re
s = open(sys.argv[1]).read()
a = s.index('".local/share/system-protection/disk-watchdog.sh"')
a = s.index("text = ''", a) + len("text = ''")
b = s.index("\n    '';", a)
t = s[a:b]
t = t.replace("'''", "''").replace("''${", "${")
t = t.replace("${ntfyBase}", "http://ntfy.test").replace("${ntfyTopic}", "topic")
t = re.sub(r"\$\{toString journalFloorDays\}", "14", t)
t = t.replace("${vmName}", "oci-test")  # #2198 the nix-substituted peer id
open(sys.argv[2], "w").write("\n".join(l[6:] if l.startswith("      ") else l for l in t.split("\n")).lstrip("\n"))
PY
}

mkbin() {  # mkbin <pct>
  mkdir -p "$W/bin"
  cat > "$W/bin/df" <<EOF
#!/bin/sh
echo "Filesystem 1024-blocks Used Available Capacity Mounted"
echo "/dev/sda1 47000000 40000000 6000000 $1% /"
EOF
  cat > "$W/bin/docker" <<'EOF'
#!/bin/sh
case "$*" in
  "system df"*) sleep 300 ;;
  ps*) echo ntfy ;;
  version*) echo 27.5.1 ;;
  *) echo "Total reclaimed space: 0B" ;;
esac
EOF
  cat > "$W/bin/curl" <<EOF
#!/bin/sh
for a in "\$@"; do case "\$a" in Title:*) echo "\$a" >> "$W/posts";; esac; done
exit 0
EOF
  for t in journalctl nix-collect-garbage sync; do printf '#!/bin/sh\nexit 0\n' > "$W/bin/$t"; done
  chmod +x "$W/bin/"*
}

runwd() {  # runwd <script> <pct>
  mkbin "$2"
  env PATH="$W/bin:$PATH" STAMP_DIR="$W/stamp" WATCHDOG_LOG="$W/wd.log" bash "$1" >/dev/null 2>&1 || true
}

mkdir -p "$W/stamp"
render "$SRC" "$W/wd.sh"
bash -n "$W/wd.sh" && ok "rendered disk-watchdog.sh parses" || bad "rendered script has a syntax error"

# H1 planted hang
mkbin 87
t0=$(date +%s)
env PATH="$W/bin:$PATH" STAMP_DIR="$W/stamp" WATCHDOG_LOG="$W/wd.log" timeout 120 bash "$W/wd.sh" >/dev/null 2>&1 || true
el=$(( $(date +%s) - t0 ))
[ "$el" -lt 60 ] && ok "H1 docker system df hang bounded: run took ${el}s" || bad "H1 run took ${el}s with a hanging docker system df"

# H2 unit + activation
grep -q 'TimeoutStartSec=25min' "$SRC" && grep -q 'Nice=19' "$SRC" && grep -q 'IOSchedulingClass=' "$SRC" \
  && grep -q 'rm -f /etc/systemd/system/disk-watchdog.service.d/override.conf' "$SRC" \
  && ok "H2 unit timeout 25 min, nice/ionice, stray 90 s drop-in removed" || bad "H2 unit/activation"

# B1..B3 bands
rm -rf "$W/stamp" "$W/posts"; mkdir -p "$W/stamp"
for i in 1 2 3; do runwd "$W/wd.sh" 87; done
n=$(grep -c . "$W/posts" 2>/dev/null || echo 0)
[ "$n" = 1 ] && grep -q '(WARN)' "$W/posts" && ok "B1 three runs at 87% -> 1 post" || bad "B1 $n posts at 87%"
runwd "$W/wd.sh" 91
n=$(grep -c . "$W/posts")
[ "$n" = 2 ] && tail -1 "$W/posts" | grep -q '(CRIT)' && ok "B2 climb to 91% -> CRIT post" || bad "B2 $n posts"
runwd "$W/wd.sh" 80; runwd "$W/wd.sh" 80
n=$(grep -c . "$W/posts")
[ "$n" = 3 ] && tail -1 "$W/posts" | grep -q 'resolved' && ok "B3 below WARN -> one resolved post, then silence" || bad "B3 $n posts"

# B4 mutation
sed 's/if \[ "\$(_rank "\$_band")" -gt "\$(_rank "\$_prev")" \] || \[ "\$(_age "\$BAND_FILE")" -gt 86400 \]; then/if true; then/' "$W/wd.sh" > "$W/wd-mut.sh"
cmp -s "$W/wd.sh" "$W/wd-mut.sh" && bad "B4 mutation anchor not found"
rm -rf "$W/stamp" "$W/posts"; mkdir -p "$W/stamp"
for i in 1 2 3; do runwd "$W/wd-mut.sh" 87; done
n=$(grep -c . "$W/posts" 2>/dev/null || echo 0)
[ "$n" = 3 ] && ok "B4 mutant without the band check posts $n times (test bites)" || bad "B4 mutant posts $n"

# J1..J2 janitor path: the fake container only has the entrypoint its image ships
ENTRY=/app/entrypoint.sh
DECL="$HERE/../../../../../../a_solutions/infra-ops_disk-janitor/build.json"
if [ -f "$DECL" ]; then
  d=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["docker"]["native_build"]["entrypoint"])' "$DECL")
  [ "$d" = "$ENTRY" ] && ok "J0 disk-janitor/build.json declares $ENTRY" || bad "J0 disk-janitor/build.json declares $d, test expects $ENTRY"
fi
janitor_ran() {  # janitor_ran <script>
  mkbin 87
  cat > "$W/bin/docker" <<EOF
#!/bin/sh
case "\$*" in
  ps*) echo disk-janitor ;;
  "exec "*" disk-janitor $ENTRY --aggressive") echo ran >> "$W/janitor" ;;
  exec*) exit 127 ;;
  version*) echo 27.5.1 ;;
esac
EOF
  rm -rf "$W/stamp" "$W/janitor"; mkdir -p "$W/stamp"
  env PATH="$W/bin:$PATH" STAMP_DIR="$W/stamp" WATCHDOG_LOG="$W/wd.log" bash "$1" >/dev/null 2>&1 || true
  [ -s "$W/janitor" ]
}
janitor_ran "$W/wd.sh" && ok "J1 janitor runs $ENTRY --aggressive at 87%" || bad "J1 janitor not run at $ENTRY"
sed "s#disk-janitor $ENTRY#disk-janitor /usr/local/bin/entrypoint.sh#" "$W/wd.sh" > "$W/wd-mut.sh"
cmp -s "$W/wd.sh" "$W/wd-mut.sh" && bad "J2 mutation anchor not found"
janitor_ran "$W/wd-mut.sh" && bad "J2 mutant with the old path still passes" || ok "J2 mutant with the old path is caught"

rm -rf "$W"
[ "$fails" = 0 ] && echo "PASS test-disk-watchdog-hang-and-bands" || { echo "FAILED $fails"; exit 1; }
