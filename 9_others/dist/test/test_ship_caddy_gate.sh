#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_ship_caddy_gate.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# Test: Ship deploys Caddy (hub or edge) only when the validate guard is green on the commit it deploys (#2458).
# 2026-12-26: run 51911756921 deployed the hub while the guard was red for the same push.
# Checks ship.yml's wiring, runs the deploy job's own "Select services that built" block against every gate result,
# then proves mutants of ship.yml (no gate, a gate that accepts pending, ...) fail.
set -eu
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
python3 - "$REPO_ROOT/1_cicd/src/cicd/ship.yml" <<'PY'
import os, subprocess, sys, tempfile, yaml

GUARD = "diegonmarcos/cloudy-u-containers/.github/workflows/caddy-validate-guard.yml@main"
SRC = open(sys.argv[1]).read()

def select(run, gate, work):
    out = os.path.join(work, "out")
    open(out, "w").close()
    env = dict(os.environ, VM="vm", CHANGED="", TRACE=os.path.join(work, "t.json"), CADDY_GATE=gate, GITHUB_OUTPUT=out)
    subprocess.run(["bash", "-c", run], env=env, check=True, capture_output=True)
    return dict(l.split("=", 1) for l in open(out).read().splitlines())

def problems(src):
    jobs = yaml.safe_load(src)["jobs"]
    bad = []
    gate, dep = jobs.get("caddy-gate", {}), jobs["deploy"]
    if gate.get("uses") != GUARD:
        bad.append("caddy-gate does not run the validate guard")
    if gate.get("with", {}).get("sha") != "${{ needs.detect.outputs.containers_sha }}":
        bad.append("the guard does not run on the commit detect decided from")
    cond = gate.get("if", "")
    if "'infra-sec_caddy'" not in cond or '"changed_dirs":""' not in cond:
        bad.append("caddy-gate can be skipped for a leg that deploys Caddy")
    if "caddy-gate" not in dep.get("needs", []):
        bad.append("deploy does not need caddy-gate")
    steps = dep["steps"]
    built = next(s for s in steps if s.get("id") == "built")
    if built.get("env", {}).get("CADDY_GATE") != "${{ needs.caddy-gate.result }}":
        bad.append("the deploy selection does not read the gate result")
    if not any(s.get("if") == "always() && steps.built.outputs.blocked != ''" and "exit 1" in s.get("run", "") for s in steps):
        bad.append("a refused Caddy deploy does not turn the run red")
    with tempfile.TemporaryDirectory() as w:
        open(os.path.join(w, "t.json"), "w").write('{"services":[{"dir":"infra-sec_caddy","status":"ok"},'
            '{"dir":"infra-sec_caddy-public","status":"ok"},{"dir":"other","status":"ok"}]}')
        o = select(built["run"], "success", w)
        if o.get("dirs") != "infra-sec_caddy infra-sec_caddy-public other" or o.get("blocked"):
            bad.append("a green guard does not deploy Caddy")
        for res in ("failure", "pending", "", "cancelled", "skipped"):
            o = select(built["run"], res, w)
            if o.get("dirs") != "other" or o.get("blocked") != "infra-sec_caddy infra-sec_caddy-public":
                bad.append(f"gate result '{res}' deploys Caddy")
    return bad

found = problems(SRC)
if found:
    sys.exit("\n".join("::error::" + b for b in found))
print("  ok   ship.yml: Caddy deploys only behind a green guard on the same commit")

for name, old, new in (
    ("no gate job", "  caddy-gate:\n", "  caddy-gate-off:\n"),
    ("deploy without the need", "needs: [detect, build, caddy-gate]", "needs: [detect, build]"),
    ("selection ignores the gate", '[ "${CADDY_GATE:-}" != success ]', "false"),
    ("gate accepts pending", '[ "${CADDY_GATE:-}" != success ]', '[ "${CADDY_GATE:-}" != success ] && [ "$CADDY_GATE" != pending ]'),
    ("gate accepts no result", '[ "${CADDY_GATE:-}" != success ]', '[ -n "${CADDY_GATE:-}" ] && [ "$CADDY_GATE" != success ]'),
    ("gate on another commit", "sha: ${{ needs.detect.outputs.containers_sha }}", "sha: main"),
    ("refusal stays green", "if: always() && steps.built.outputs.blocked != ''", "if: false"),
):
    assert old in SRC, f"mutant '{name}' no longer applies"
    if not problems(SRC.replace(old, new, 1)):
        sys.exit(f"::error::mutant '{name}' passes the test")
    print(f"  ok   mutant is red: {name}")
PY
