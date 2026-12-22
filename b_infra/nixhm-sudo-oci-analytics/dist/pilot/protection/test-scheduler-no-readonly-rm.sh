#!/bin/sh

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : work-goA-ti/b_infra/nixhm-sudo-oci-analytics/src/pilot/protection/test-scheduler-no-readonly-rm.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-nix-homemanager-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# Test H8b: scheduler.nix must NOT contain the dead `rm -f ~/.nix-profile/bin/docker`
# block. That path is a symlink into a read-only nix store merged directory, so
# the rm silently no-ops and emits misleading success messages. The real fix for
# stale docker-real wrappers is a fresh `home-manager switch` (per H8).
set -eu

SRC="$(cd "$(dirname "$0")" && pwd)/scheduler.nix"
fail=0
ok()   { printf "  [ok] %s\n"   "$1"; }
nope() { printf "  [FAIL] %s\n" "$1"; fail=1; }

# 1. The dead block must be gone
if grep -q 'rm -f "\$_nix_docker"' "$SRC"; then
    nope "dead nix-profile rm block still present"
else
    ok "dead nix-profile rm block removed"
fi

# 2. A comment must explain why (so future contributors don't re-add it)
if grep -q "read-only nix store" "$SRC"; then
    ok "comment explaining the read-only-store pitfall is present"
else
    nope "comment explaining the pitfall is missing"
fi

# 3. The still-valid `/usr/local/bin` wrapper cleanup must remain
if grep -q "stale docker wrappers" "$SRC" && grep -q "/usr/local/bin/docker-real" "$SRC"; then
    ok "valid /usr/local/bin wrapper cleanup loop kept"
else
    nope "valid /usr/local/bin cleanup loop missing"
fi

# 4. #2233 the deferred restart names a unit that exists (ssh on Ubuntu, sshd elsewhere) and clears a previously failed one
T=$(mktemp -d)
cat > "$T/systemctl" <<'STUB'
#!/bin/sh
case "$1" in
  cat) [ "$HAS_SSHD" = 1 ] ;;
  *) echo "systemctl $*" >> "$LOG" ;;
esac
STUB
cat > "$T/systemd-run" <<'STUB'
#!/bin/sh
echo "run $*" >> "$LOG"
STUB
chmod +x "$T/systemctl" "$T/systemd-run"
sed -n '/# >>> sshd-restart/,/# <<< sshd-restart/p' "$SRC" | sed "s|\${pkgs.systemd}/bin/||" > "$T/block.sh"
restart_case() { : > "$T/log"; PATH="$T:$PATH" LOG="$T/log" HAS_SSHD="$1" SUDO= sh -eu "$2" >/dev/null 2>&1; }
restart_case 0 "$T/block.sh"
if grep -q 'run .*systemctl restart ssh$' "$T/log" && head -1 "$T/log" | grep -q 'reset-failed sshd-scheduler-restart'; then
    ok "Ubuntu: clears the failed unit, then restarts ssh"
else
    nope "Ubuntu: the deferred restart does not target ssh: $(cat "$T/log")"
fi
restart_case 1 "$T/block.sh"
if grep -q 'run .*systemctl restart sshd$' "$T/log"; then ok "sshd hosts: restarts sshd"; else nope "sshd host: $(cat "$T/log")"; fi
sed 's/SSHD_UNIT=ssh$/SSHD_UNIT=sshd/' "$T/block.sh" > "$T/mutant.sh"
restart_case 0 "$T/mutant.sh"
if grep -q 'run .*systemctl restart ssh$' "$T/log"; then nope "mutant not caught"; else ok "mutation: without the unit choice the Ubuntu check fails"; fi
rm -rf "$T"

[ $fail -eq 0 ] && { echo "[test] ALL CHECKS PASSED"; exit 0; }
echo "[test] FAILED"; exit 1
