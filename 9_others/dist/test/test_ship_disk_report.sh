#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_ship_disk_report.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2096 P3: every ship logs a READ-ONLY disk report of the VM next to the headroom line (root usage,
# docker system df, the 15 largest volumes, journal and /var/log sizes), and a failed report never
# fails the ship. ssh is stubbed: no VM, no network.
set -u
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(_d="$SCRIPT_DIR"; while [ "$_d" != "/" ] && [ ! -e "$_d/.git" ]; do _d="$(dirname "$_d")"; done; printf '%s' "$_d")"
LIB="$REPO_ROOT/1_cicd/src/scripts/cloud-ship-disk-headroom.sh"
D="$REPO_ROOT/1_cicd/src/scripts/cloud-ship-ci-builder-dispatch.sh"
[ -f "$LIB" ] || { echo "FAIL: $LIB missing"; exit 1; }
pass=0; fail=0
ck() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "  ok   $1"; else fail=$((fail+1)); echo "  FAIL $1: expected '$3', got '$2'"; fi; }

W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
mkdir "$W/bin"
cat > "$W/bin/ssh" <<'STUB'
#!/usr/bin/env bash
cmd="${@: -1}"
echo "$cmd" >> "$STUB_LOG"
cat > "$STUB_IN"
[ "${STUB_FAIL:-0}" = 1 ] && exit 255
printf 'root: 137G used, 7G free (95%%)\nvolume: 18.55GB gitea_gitea_data\n'
STUB
chmod +x "$W/bin/ssh"
export PATH="$W/bin:$PATH" STUB_LOG="$W/log" STUB_IN="$W/in"
OUT="$W/out"
log() { echo "$*" >> "$OUT"; }; log_error() { echo "ERR $*" >> "$OUT"; }

run() { : > "$STUB_LOG"; : > "$OUT"; ( . "$LIB"; ship_disk_report vm-x ); echo $?; }

ck "report runs and returns 0"                     "$(run)" "0"
ck "  ... one ssh call, the script on stdin"       "$(cat "$STUB_LOG")" "bash -s"
ck "  ... the VM's lines are logged, indented"     "$(grep -c '^    volume: 18.55GB gitea_gitea_data$' "$OUT")" "1"
ck "  ... under a 'disk report vm-x' header"       "$(grep -c '^disk report vm-x:$' "$OUT")" "1"
ck "ssh failure -> warn, still 0"                  "$(STUB_FAIL=1 run)" "0"
ck "  ... and says so"                             "$(grep -c 'disk report on vm-x unavailable' "$OUT")" "1"

# the remote script measures everything the proposal names, and deletes nothing
R="$( . "$LIB"; printf '%s' "$SHIP_DISK_REPORT_REMOTE")"
for want in 'df -Ph /' 'docker system df' 'docker system df -v' 'head -15' 'journalctl --disk-usage' 'du -sh /var/log'; do
  ck "remote script measures: $want" "$(printf '%s' "$R" | grep -cF -- "$want" | awk '{print ($1>0)?"yes":"no"}')" "yes"
done
ck "remote script is read only (no rm/prune/rmi/vacuum/truncate/kill)" \
  "$(printf '%s' "$R" | grep -c -E '\brm\b|prune|rmi|vacuum|truncate|\bkill\b|docker (stop|restart|volume rm)')" "0"
ck "remote script parses as bash" "$(printf '%s' "$R" | bash -n 2>&1 && echo ok)" "ok"
# journal size parse: the number, never the sentence's trailing period
ck "journal size parse" "$(echo 'Archived and active journals take up 124.3M in the file system.' | grep -oE '[0-9]+(\.[0-9]+)?[KMGT]?B?' | head -1)" "124.3M"

# wired in: right before the headroom guard, inside the non-build branch, never able to stop the ship
ln_rep="$(grep -n 'ship_disk_report "\$VM"' "$D" | head -1 | cut -d: -f1)"
ln_guard="$(grep -n 'ship_disk_headroom_guard "\$VM"' "$D" | head -1 | cut -d: -f1)"
ck "dispatch reports before the guard" "$([ -n "$ln_rep" ] && [ -n "$ln_guard" ] && [ "$ln_rep" -lt "$ln_guard" ] && echo yes || echo no)" "yes"
ck "the report call cannot fail the ship" "$(grep -c 'ship_disk_report "\$VM" || true' "$D")" "1"
ck "build-only ship skips the report" "$(python3 -I - "$D" <<'PY'
import sys
s = open(sys.argv[1]).read()
g = s.index('ship_disk_report "$VM"')
c = s.rfind('if [ "$SHIP_VERB" != "ship-build" ]', 0, g)
print("yes" if c != -1 and "\nfi\n" not in s[c:g] else "no")
PY
)" "yes"

echo ""; echo "  passed $pass, failed $fail"
[ "$fail" -eq 0 ] || exit 1
