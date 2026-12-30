#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_ship_trace_collect.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# Test: Collect traces keeps the build AND the deploy trace of a VM. Both artifacts hold <vm>.json.
# 2026-12-30: run 52819488551 downloaded them with merge-multiple into one path; the two writes mixed and jq failed
# ('Cannot index number with string "vm"'). Runs ship.yml's own "Push traces" block, then proves mutants fail.
set -eu
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
python3 - "$REPO_ROOT/1_cicd/src/cicd/ship.yml" <<'PY'
import json, os, subprocess, sys, tempfile, yaml

SRC = open(sys.argv[1]).read()
# git clone makes the target directory (with any history already there); every other git call is a no-op
STUB = 'git() { if [ "$1" = clone ]; then mkdir -p "$CD"; cp -r "$SEED/." "$CD"; fi; }\nssh-keyscan() { :; }\n'

def trace(n):
    return json.dumps({"vm": "vm", "n": n, "services": []}, indent=2) + "\n"

def collect(run, layout, history=None):
    with tempfile.TemporaryDirectory() as w:
        ws, seed, cd = (os.path.join(w, d) for d in ("ws", "seed", "cd"))
        os.makedirs(seed)
        os.makedirs(ws)
        for path, body in list(layout.items()) + ([("../seed/reports/traces-gha/vm.json", history)] if history else []):
            p = os.path.join(ws, path)
            os.makedirs(os.path.dirname(p), exist_ok=True)
            open(p, "w").write(body)
        env = dict(os.environ, HOME=w, GITHUB_WORKSPACE=ws, CD=cd, SEED=seed)
        r = subprocess.run(["bash", "-e", "-c", STUB + run.replace("/tmp/cd", cd)], cwd=ws, env=env, capture_output=True, text=True)
        out = os.path.join(cd, "reports/traces-gha/vm.json")
        files = os.listdir(os.path.dirname(out)) if os.path.isdir(os.path.dirname(out)) else []
        if set(files) - {"vm.json"}:
            return r.returncode, files  # something that is not a trace was collected
        return r.returncode, [e["n"] for e in json.load(open(out))] if files else []

def problems(src):
    steps = yaml.safe_load(src)["jobs"]["collect-traces"]["steps"]
    down = next(s for s in steps if s.get("uses", "").startswith("actions/download-artifact"))["with"]
    run = next(s for s in steps if s.get("name") == "Push traces")["run"]
    bad = []
    if down.get("merge-multiple"):
        bad.append("merge-multiple writes the build and deploy <vm>.json into one file")
    both = {"traces/trace-deploy-vm/vm.json": trace(2), "traces/trace-build-vm/vm.json": trace(1),
            "traces/trace-build-vm/digests/svc.json": '{"digest":"x"}'}
    if collect(run, both) != (0, [1, 2]):
        bad.append("build and deploy traces are not both appended, build first")
    if collect(run, both, '[{"vm":"vm","n":0}]') != (0, [0, 1, 2]):
        bad.append("the traces are not appended to the history")
    # download-artifact extracts flat when only one artifact matches
    if collect(run, {"traces/vm.json": trace(1), "traces/digests/svc.json": "{}"}) != (0, [1]):
        bad.append("a single flat artifact is not collected")
    if collect(run, {}) != (0, []):
        bad.append("a run with no trace fails")
    return bad

found = problems(SRC)
if found:
    sys.exit("\n".join("::error::" + b for b in found))
print("  ok   ship.yml: build and deploy traces are both collected")

for name, old, new in (
    ("merged download", "pattern: trace-*\n", "pattern: trace-*\n          merge-multiple: true\n"),
    ("top level only", "find traces -name", "find traces -maxdepth 1 -name"),
    ("digests collected", " ! -path '*/digests/*'", ""),
):
    assert old in SRC, f"mutant '{name}' no longer applies"
    if not problems(SRC.replace(old, new, 1)):
        sys.exit(f"::error::mutant '{name}' passes the test")
    print(f"  ok   mutant is red: {name}")
PY
