#!/bin/sh

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_vm_pilotd_conf_fields.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# The rendered vm-pilotd config may only carry fields the PINNED release binary accepts: it decodes with
# DisallowUnknownFields, so one new field crash-loops the daemon on every host (2026-12-23, "unknown field warn_need").
# The accepted fields of the pinned source tree are committed in fixtures/vm-pilotd-pinned-fields.json (a CI checkout is
# shallow); bumping releaseTag in agents/vm-pilotd.nix turns this red until the fixture is regenerated, and where the
# tree object is present the fixture is checked against it. Regenerate: sh test_vm_pilotd_conf_fields.sh --write
set -u
ROOT="$(cd "$(dirname "$0")" && pwd)"
while [ ! -d "$ROOT/b_infra/_shared/vm-pilot/src/modules" ] && [ "$ROOT" != "/" ]; do ROOT="$(dirname "$ROOT")"; done
ROOT="$ROOT" MODE="${1:-check}" python3 - <<'PY'
import json, os, re, subprocess, sys
ROOT, MODE = os.environ["ROOT"], os.environ["MODE"]
NIX = open(f"{ROOT}/b_infra/_shared/vm-pilot/src/modules/agents/vm-pilotd.nix").read()
FIX = f"{ROOT}/9_others/test/fixtures/vm-pilotd-pinned-fields.json"
tag = re.search(r'releaseTag = "([^"]+)"', NIX).group(1)


def struct_fields(go):
    """dotted json paths of the runner's Config struct"""
    body = go[go.index("type Config struct {"):]
    out, stack = [], []
    for line in body.split("\n")[1:]:
        s = line.strip()
        if s.endswith("struct {"):
            stack.append(None)
            continue
        m = re.search(r'json:"([a-z0-9_]+)', s)
        if s.startswith("}"):
            if not stack:
                break
            names = stack.pop()
            if m:
                out.append(m.group(1))
                out += [f"{m.group(1)}.{n}" for n in (names or [])]
            continue
        if m:
            if stack:
                stack[-1] = (stack[-1] or []) + [m.group(1)]
            else:
                out.append(m.group(1))
    return sorted(out)


def conf_fields(nix):
    """dotted paths of the `conf = { ... };` attribute set the module renders"""
    body = nix[nix.index("\n  conf = {\n") + len("\n  conf = {\n"):]
    out, stack = [], []
    for line in body.split("\n"):
        s = line.strip()
        if s == "};":
            if not stack:
                break
            stack.pop()
            continue
        m = re.match(r"([a-z0-9_]+) = (.*)$", s)
        if m:
            out.append(".".join(stack + [m.group(1)]))
            if m.group(2) == "{":
                stack.append(m.group(1))
    return sorted(out)


tree = tag.rsplit("-", 1)[1]
r = subprocess.run(["git", "-C", ROOT, "show", f"{tree}:internal/runner/runner.go"], capture_output=True, text=True,
                   env=dict(os.environ, GIT_OPTIONAL_LOCKS="0"))
pinned = struct_fields(r.stdout) if r.returncode == 0 else None
if MODE == "--write":
    assert pinned, "the pinned tree is not in this checkout"
    json.dump({"releaseTag": tag, "fields": pinned}, open(FIX, "w"), indent=1)
    sys.exit(0)
fx = json.load(open(FIX))


def check(nix):
    unknown = [f for f in conf_fields(nix) if f not in fx["fields"]]
    bad = [f"the config carries fields the pinned binary rejects: {unknown}"] if unknown else []
    if fx["releaseTag"] != re.search(r'releaseTag = "([^"]+)"', nix).group(1):
        bad.append("releaseTag was bumped: regenerate the fixture (--write)")
    return bad


fails = check(NIX)
if pinned is not None and pinned != fx["fields"]:
    fails.append("the fixture differs from the pinned tree")
if len(conf_fields(NIX)) < 20 or "shedder.need" not in conf_fields(NIX):
    fails.append(f"the config parser reads nothing: {conf_fields(NIX)}")
mutant = NIX.replace("      need = cfg", "      warn_need = 20;\n      need = cfg", 1)
assert mutant != NIX
if not check(mutant):
    fails.append("mutant (a field the binary does not know) not caught")
for f in fails:
    print("  FAIL " + f)
print("FAIL" if fails else "PASS")
sys.exit(1 if fails else 0)
PY
