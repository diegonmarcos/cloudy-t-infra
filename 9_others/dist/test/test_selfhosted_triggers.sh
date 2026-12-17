#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_selfhosted_triggers.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2166 step 4 (owner decision): the self-hosted runners on oci-apps mount docker.sock, so any job that can land on them is
# root-equivalent on that host. Guard: every job whose runs-on is (or can resolve to) a self-hosted label must sit in a workflow
# triggered ONLY by push to main, workflow_dispatch, schedule, workflow_run from main, or repository_dispatch (needs a token with
# write access to this repo, exactly like workflow_dispatch; the containers courier uses it). Never pull_request,
# pull_request_target, issue/comment/review events or a push/workflow_run that is not pinned to main.
# A runs-on that is an expression (matrix.*, inputs.*, vars.*, a ternary) counts as self-hosted: it can resolve to one.
# Sources checked: .github/workflows/*.yml (generated) and 1_cicd/src/cicd/*.yml (source). Mutations prove each rule.
set -u
ROOT="$(cd "$(dirname "$0")" && pwd)"
while [ ! -f "$ROOT/mesh.json" ] && [ "$ROOT" != "/" ]; do ROOT="$(dirname "$ROOT")"; done
pass=0; fail=0
ck() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "  ok   $1"; else fail=$((fail+1)); echo "  FAIL $1 (want '$3', got '$2')"; fi; }
chk() { python3 -I - "$@" <<'PY'
import glob, sys, yaml
files = []
for d in sys.argv[1:]: files += sorted(glob.glob(d + "/*.yml"))
ALLOWED = {"push", "workflow_dispatch", "schedule", "workflow_run", "repository_dispatch"}
def triggers(d):
    on = d.get(True, d.get("on"))
    if isinstance(on, str): return {on: None}
    if isinstance(on, list): return {k: None for k in on}
    return on or {}
def selfhosted(ro):
    s = str(ro).lower()
    if "ubuntu-" in s and "${{" not in s and "self-hosted" not in s: return False
    if isinstance(ro, str) and "${{" not in ro and ro.startswith(("ubuntu-", "windows-", "macos-")): return False
    return True
p = []
for f in files:
    try: d = yaml.safe_load(open(f))
    except Exception: continue
    if not isinstance(d, dict): continue
    bad_jobs = [jn for jn, j in (d.get("jobs") or {}).items() if isinstance(j, dict) and "runs-on" in j and selfhosted(j["runs-on"])]
    if not bad_jobs: continue
    tr = triggers(d)
    for t in tr:
        if t not in ALLOWED: p.append("%s: jobs %s can run self-hosted but the workflow is triggered by %s" % (f, bad_jobs, t))
    for t in ("push", "workflow_run"):
        if t in tr:
            br = (tr[t] or {}).get("branches") if isinstance(tr[t], dict) else None
            if br != ["main"]: p.append("%s: %s trigger must be pinned to branches [main], is %r" % (f, t, br))
print("; ".join(p) or "ok")
PY
}
ck "workflows that can run self-hosted are triggered only by trusted events (generated + source)" "$(chk "$ROOT/.github/workflows" "$ROOT/1_cicd/src/cicd")" ok
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
base() { cat <<Y
name: t
on:
$1
jobs:
  deploy:
    runs-on: \${{ matrix.runner_label || 'ubuntu-latest' }}
    steps: [{run: "true"}]
Y
}
m() { base "$2" > "$W/w.yml"; ck "mutation: $1 is refused" "$([ "$(chk "$W")" != ok ] && echo refused)" refused; }
m "pull_request" $'  pull_request:\n  push:\n    branches: [main]'
m "pull_request_target" $'  pull_request_target:'
m "an unpinned push" $'  push:'
m "a push to another branch" $'  push:\n    branches: [main, dev]'
m "workflow_run not pinned to main" $'  workflow_run:\n    workflows: [x]\n    types: [completed]'
m "issue_comment" $'  issue_comment:'
base $'  push:\n    branches: [main]\n  workflow_dispatch:\n  schedule:\n    - cron: "0 3 * * *"\n  workflow_run:\n    workflows: [x]\n    branches: [main]\n  repository_dispatch:' > "$W/w.yml"
ck "the allowed set passes" "$(chk "$W")" ok
printf 'name: t\non:\n  pull_request:\njobs:\n  b:\n    runs-on: ubuntu-latest\n    steps: [{run: "true"}]\n' > "$W/w.yml"
ck "a GitHub-hosted job may still run on pull_request" "$(chk "$W")" ok
echo "selfhosted-triggers: passed $pass, failed $fail"; [ "$fail" -eq 0 ]
