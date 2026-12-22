#!/bin/sh

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_rescue_ssh_restart_2189.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2189: dropbear exits 1 when systemd stops it, so each restart of rescue-ssh.service is logged as
# "Failed with result 'exit-code'" and journal-ntfy pages it (err, then resolved, dozens a day on every
# VM). The activation restarted the unit on every home-manager run; it must restart it only when the
# unit or one of its scripts changed, or when it is not active. Static guard with mutations.
set -u
ROOT="$(cd "$(dirname "$0")" && pwd)"
while [ ! -d "$ROOT/b_infra/_shared/vm-pilot/src/modules/protection" ] && [ "$ROOT" != "/" ]; do ROOT="$(dirname "$ROOT")"; done
F="$ROOT/b_infra/_shared/vm-pilot/src/modules/protection/rescue-ssh.nix"
fail=0; ok(){ echo "  ok   $1"; }; bad(){ echo "  FAIL $1"; fail=1; }
check() { python3 -I - "$1" <<'PY'
import re, sys
s = open(sys.argv[1]).read()
act = s[s.index('home.activation.installRescueSsh'):]
out = []
cmps = re.findall(r'cmp -s "\$SRC/(rescue-ssh[^"]+)" (/\S+) 2>/dev/null \|\| CHANGED=1', act)
if sorted(c[0] for c in cmps) == ["rescue-ssh-bind.sh", "rescue-ssh-setup.sh", "rescue-ssh.service"]: out.append("all-inputs-compared")
first_cp = act.find('cp -f "$SRC/rescue-ssh')
if cmps and all(act.find('cmp -s "$SRC/' + c[0]) < first_cp for c in cmps): out.append("compared-before-copy")
restarts = [m.start() for m in re.finditer(r'systemctl restart rescue-ssh\.service', act)]
gate = re.search(r'if \[ "\$CHANGED" = 1 \] \|\| ! \$SUDO systemctl is-active --quiet rescue-ssh\.service; then\s*\n\s*\$SUDO systemctl restart rescue-ssh\.service', act)
if len(restarts) == 1 and gate: out.append("restart-gated")
print(" ".join(out))
PY
}
WANT="all-inputs-compared compared-before-copy restart-gated"
got="$(check "$F")"; [ "$got" = "$WANT" ] && ok "real module: $WANT" || bad "real module: want '$WANT', got '$got'"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
mut() { # name, python expression on s, token that must disappear
  python3 -I - "$F" "$TMP/m.nix" "$2" <<'PY'
import sys
src, dst, code = sys.argv[1:4]
s = open(src).read(); n = eval(code, {"s": s})
assert n != s, "mutation changed nothing"
open(dst, "w").write(n)
PY
  case " $(check "$TMP/m.nix") " in *" $3 "*) bad "mutation '$1' not caught";; *) ok "mutation RED: $1";; esac
}
mut "unit file not compared" 's.replace("    $SUDO cmp -s \"$SRC/rescue-ssh.service\" /etc/systemd/system/rescue-ssh.service 2>/dev/null || CHANGED=1\n", "")' all-inputs-compared
mut "compare after the copy" 's.replace("    $SUDO cmp -s \"$SRC/rescue-ssh-setup.sh\" /opt/scripts/rescue-ssh-setup.sh 2>/dev/null || CHANGED=1\n", "").replace("    $SUDO chmod +x", "    $SUDO cmp -s \"$SRC/rescue-ssh-setup.sh\" /opt/scripts/rescue-ssh-setup.sh 2>/dev/null || CHANGED=1\n    $SUDO chmod +x")' compared-before-copy
mut "unconditional restart back" 's.replace("    if [ \"$CHANGED\" = 1 ] || ! $SUDO systemctl is-active --quiet rescue-ssh.service; then\n", "    if true; then\n")' restart-gated
[ "$fail" -eq 0 ] && echo PASS || { echo FAIL; exit 1; }
