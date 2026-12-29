#!/bin/sh

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_data_publisher_hang_guard.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# data-publisher: TimeoutStartSec is only the hang guard (90 s), and activation never waits for a run.
# A 30 s guard failed the unit on oci-analytics while a container ship stalled `docker ps`. Mutants turn it red.
set -u
ROOT="$(cd "$(dirname "$0")" && pwd)"
while [ ! -d "$ROOT/b_infra/_shared/vm-pilot/src/modules" ] && [ "$ROOT" != "/" ]; do ROOT="$(dirname "$ROOT")"; done
ROOT="$ROOT" python3 - <<'PY'
import os, re, sys
ROOT = os.environ["ROOT"] + "/b_infra/_shared/vm-pilot/"
REL = "modules/agents/data-publisher.nix"


def run(src):
    """-> list of failures"""
    bad = []
    if re.findall(r"^ +TimeoutStartSec=(\d+)$", src, re.M) != ["90"]:
        bad.append("TimeoutStartSec is not the single 90 s hang guard")
    kicks = [l.strip() for l in src.split("\n") if re.search(r"systemctl start\b.*data-publisher\.service", l)]
    if len(kicks) != 1 or not re.match(r"timeout \d+ \$SUDO systemctl start --no-block ", kicks[0]):
        bad.append(f"activation must start the service once, bounded and --no-block: {kicks}")
    return bad


SRC = open(ROOT + "src/" + REL).read()
fails = run(SRC)
# the dist copy is what ships: same verdict
fails += ["dist: " + f for f in run(open(ROOT + "dist/" + REL).read())]
for name, old, new in (("back to 30 s", "TimeoutStartSec=90", "TimeoutStartSec=30"),
                       ("blocking kick", "start --no-block data-publisher.service", "start data-publisher.service"),
                       ("unbounded kick", "timeout 10 $SUDO systemctl start --no-block", "$SUDO systemctl start --no-block")):
    mutant = SRC.replace(old, new)
    if mutant == SRC:
        fails.append("mutant did not apply: " + name)
    elif not run(mutant):
        fails.append("mutant not caught: " + name)
for f in fails:
    print("  FAIL " + f)
print("FAIL" if fails else "PASS")
sys.exit(1 if fails else 0)
PY
