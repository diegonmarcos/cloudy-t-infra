#!/bin/sh

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : b_infra/nixhm-sudo-oci-analytics/src/pilot/infra/test-prune-maintenance-bounds.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-nix-homemanager-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# test-prune-maintenance-bounds.sh: the nightly prune finishes when `docker system df` hangs.
# Runs the REAL script text cut out of prune-maintenance.nix with stand-in docker, nix, apt and journalctl.
#   P1  a hanging `docker system df` does not hold the run: it reaches "=== done ===", says
#       "unmeasured", and still runs every prune
#   P2  mutation: without the timeout the same run does not finish
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
NIX="$HERE/prune-maintenance.nix"
d=$(mktemp -d)
mkdir -p "$d/bin"
# the script body, with nix string escapes undone and its own PATH line removed (the stand-ins must win)
python3 - "$NIX" > "$d/prune.sh" <<'PY'
import re, sys
s = open(sys.argv[1]).read()
body = re.search(r"infra-prune-maintenance\.sh\" = \{.*?text = ''\n(.*?)\n    '';\n", s, re.S).group(1)
body = body.replace("''${", "${").replace("${toString journalFloorDays}", "7")
print("\n".join(l for l in body.splitlines() if 'export PATH="/nix' not in l))
PY
grep -q '=== done ===' "$d/prune.sh" || { echo "FAIL script extraction"; exit 1; }
for c in nix-env nix-collect-garbage nix-store apt-get journalctl; do
  printf '#!/bin/sh\nexit 0\n' > "$d/bin/$c"
done
{
  echo '#!/bin/sh'
  echo 'case "$1 $2" in'
  echo '  "system df") exec sleep 30 ;;'
  echo '  "version --format") echo 27 ;;'
  echo "  *) echo \"\$1 \$2\" >> \"$d/calls\" ;;"
  echo 'esac'
} > "$d/bin/docker"
chmod +x "$d/bin/"*
run() { env PATH="$d/bin:$PATH" DF_TIMEOUT=1 timeout 20 bash "$1" 2>&1; }
fails=0
out=$(run "$d/prune.sh" || true)
if printf '%s\n' "$out" | grep -q '=== done ===' && [ "$(printf '%s\n' "$out" | grep -c 'unmeasured')" = 2 ] \
   && [ "$(grep -c 'prune' "$d/calls")" = 3 ]; then
  echo "ok   P1 hanging docker system df: run finishes, all three docker prunes ran"
else
  echo "FAIL P1: $out"; fails=1
fi
sed 's/timeout \${DF_TIMEOUT:-60} docker/docker/' "$d/prune.sh" > "$d/mut.sh"
cmp -s "$d/prune.sh" "$d/mut.sh" && { echo "FAIL P2 mutation did not apply"; fails=1; }
if run "$d/mut.sh" | grep -q '=== done ==='; then echo "FAIL P2 mutant finished (test does not bite)"; fails=1
else echo "ok   P2 mutant without the timeout does not finish"; fi
[ "$fails" = 0 ] && echo "PASS test-prune-maintenance-bounds" || exit 1
