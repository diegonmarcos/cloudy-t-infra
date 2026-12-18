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
import glob, re, sys, yaml
DISPATCH_TYPES = {"containers-push"}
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
import os
docs = {}
for f in files:
    try:
        d = yaml.safe_load(open(f))
        if isinstance(d, dict): docs[f] = d
    except Exception: pass
# a reusable workflow (workflow_call) runs in the TRIGGER context of its caller: allowed only when it has at least one caller
# in the same directory and every caller (transitively) is itself triggered only by trusted, main-pinned events
def callers_of(f):
    n = os.path.basename(f)
    return [g for g, d in docs.items() for j in (d.get("jobs") or {}).values()
            if isinstance(j, dict) and str(j.get("uses", "")).endswith("/workflows/" + n)]
def trust_problems(f, seen=()):
    tr = triggers(docs[f]); out = []
    for t in tr:
        if t == "workflow_call":
            cs = [c for c in callers_of(f) if c != f]
            if not cs: out.append("%s: workflow_call with no caller in this directory" % f)
            for c in cs:
                if c in seen: continue
                out += trust_problems(c, seen + (f,))
        elif t not in ALLOWED: out.append("%s: triggered by %s" % (f, t))
    for t in ("push", "workflow_run"):
        if t in tr:
            br = (tr[t] or {}).get("branches") if isinstance(tr[t], dict) else None
            if br != ["main"]: out.append("%s: %s trigger must be pinned to branches [main], is %r" % (f, t, br))
    return out
p = []
for f in files:
    try: d = yaml.safe_load(open(f))
    except Exception: continue
    if not isinstance(d, dict): continue
    bad_jobs = [jn for jn, j in (d.get("jobs") or {}).items() if isinstance(j, dict) and "runs-on" in j and selfhosted(j["runs-on"])]
    if not bad_jobs: continue
    # repository_dispatch is allowed on a self-hosted job ONLY when it is narrow (owner decision 2026-12-18):
    #  1. `types:` is an explicit allowlisted list, no wildcard
    #  2. no ${{ github.event.client_payload.* }} inside a `run:` block (the payload enters only through env)
    #  3. a payload commit that is used is verified to exist in the checked-out repo first (git cat-file -e on the variable)
    if "repository_dispatch" in triggers(docs[f]):
        rd = triggers(docs[f])["repository_dispatch"]
        ty = rd.get("types") if isinstance(rd, dict) else None
        if not isinstance(ty, list) or not ty or any((not isinstance(x, str)) or "*" in x or x not in DISPATCH_TYPES for x in ty):
            p.append("%s: repository_dispatch on a self-hosted workflow needs an explicit types: list drawn from %s, got %r" % (f, sorted(DISPATCH_TYPES), ty))
        for jn, j in (docs[f].get("jobs") or {}).items():
            for st in (j.get("steps") or []) if isinstance(j, dict) else []:
                if not isinstance(st, dict): continue
                run = st.get("run") or ""
                if re.search(r"\$\{\{[^}]*client_payload", run):
                    p.append("%s: job %s step %r uses client_payload inside run: (pass it through env)" % (f, jn, st.get("name", "?")))
                for k, v in (st.get("env") or {}).items():
                    if "client_payload" in str(v) and "after" in str(v):
                        assigned = re.findall(r'(\w+)="?\$\{?%s\}?"?' % re.escape(k), run)
                        ok = any(re.search(r'cat-file -e "\$\{?%s\}?\^\{commit\}"' % re.escape(a), run) for a in assigned)
                        if not ok:
                            p.append("%s: job %s step %r takes client_payload.after through %s but never verifies it with git cat-file -e before use" % (f, jn, st.get("name", "?"), k))
    for msg in trust_problems(f):
        p.append("%s (jobs %s can run self-hosted)" % (msg, bad_jobs))
print("; ".join(p) or "ok")
PY
}
ck "workflows that can run self-hosted are triggered only by trusted events (generated + source)" "$(chk "$ROOT/.github/workflows" "$ROOT/1_cicd/src/cicd")" ok
# #2144 re-scoped by #2166: no workflow may reference a ci-deploy- WireGuard identity (the lane peers are retired)
ck "no workflow references a ci-deploy- identity" "$(grep -rl 'ci-deploy-' "$ROOT/.github/workflows" "$ROOT/1_cicd/src/cicd" 2>/dev/null | wc -l | tr -d ' ')" 0
# GitHub refuses a workflow that has an empty `env:` mapping ("Unexpected value ''"); removing the last key of a block leaves one (#2166)
emptyenv() { python3 -I - "$@" <<'PY'
import glob, sys, yaml
bad = []
def walk(x, f):
    if isinstance(x, dict):
        for k, v in x.items():
            if k == "env" and v is None: bad.append(f)
            walk(v, f)
    elif isinstance(x, list):
        for v in x: walk(v, f)
for d in sys.argv[1:]:
    for f in sorted(glob.glob(d + "/*.yml")):
        try: walk(yaml.safe_load(open(f)), f)
        except Exception: pass
print(" ".join(bad) or "ok")
PY
}
ck "no workflow has an empty env: mapping" "$(emptyenv "$ROOT/.github/workflows" "$ROOT/1_cicd/src/cicd")" ok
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
base $'  push:\n    branches: [main]\n  workflow_dispatch:\n  schedule:\n    - cron: "0 3 * * *"\n  workflow_run:\n    workflows: [x]\n    branches: [main]\n  repository_dispatch:\n    types: [containers-push]' > "$W/w.yml"
ck "the allowed set passes" "$(chk "$W")" ok
printf 'name: t\non:\n  pull_request:\njobs:\n  b:\n    runs-on: ubuntu-latest\n    steps: [{run: "true"}]\n' > "$W/w.yml"
ck "a GitHub-hosted job may still run on pull_request" "$(chk "$W")" ok
# repository_dispatch narrowing: one mutation per rule
rdbase() { # rdbase <types-lines> <run-body> <env-lines>
  printf 'name: t\non:\n  push:\n    branches: [main]\n  repository_dispatch:\n%b\njobs:\n  deploy:\n    runs-on: ${{ matrix.runner_label || '"'"'ubuntu-latest'"'"' }}\n    steps:\n      - name: s\n%b        run: |\n%b\n' "$1" "$3" "$2" > "$W/rd/w.yml"; }
mkdir -p "$W/rd"
GOODRUN='          NEW="${AFTER}"\n          git cat-file -e "${NEW}^{commit}" || exit 1'
rdbase '    types: [containers-push]' "$GOODRUN" '        env:\n          AFTER: ${{ github.event.client_payload.after }}\n'
ck "repository_dispatch: explicit types, payload via env and verified, passes" "$(chk "$W/rd")" ok
rdbase '' "$GOODRUN" '        env:\n          AFTER: ${{ github.event.client_payload.after }}\n'
ck "mutation: repository_dispatch without types is refused" "$([ "$(chk "$W/rd")" != ok ] && echo refused)" refused
rdbase '    types: ["*"]' "$GOODRUN" '        env:\n          AFTER: ${{ github.event.client_payload.after }}\n'
ck "mutation: a wildcard types entry is refused" "$([ "$(chk "$W/rd")" != ok ] && echo refused)" refused
rdbase '    types: [anything-else]' "$GOODRUN" '        env:\n          AFTER: ${{ github.event.client_payload.after }}\n'
ck "mutation: a type outside the allowlist is refused" "$([ "$(chk "$W/rd")" != ok ] && echo refused)" refused
rdbase '    types: [containers-push]' '          echo "${{ github.event.client_payload.after }}"' ''
ck "mutation: client_payload expression inside a run block is refused" "$([ "$(chk "$W/rd")" != ok ] && echo refused)" refused
rdbase '    types: [containers-push]' '          NEW="${AFTER}"\n          git checkout "$NEW"' '        env:\n          AFTER: ${{ github.event.client_payload.after }}\n'
ck "mutation: payload commit used without a git cat-file -e verification is refused" "$([ "$(chk "$W/rd")" != ok ] && echo refused)" refused
# workflow_call: trusted only through its callers
mkdir -p "$W/c"; printf 'name: r\non:\n  workflow_call:\njobs:\n  b:\n    runs-on: oci-apps-ship\n    steps: [{run: "true"}]\n' > "$W/c/r.yml"
ck "mutation: a reusable self-hosted workflow with no caller is refused" "$([ "$(chk "$W/c")" != ok ] && echo refused)" refused
printf 'name: c\non:\n  schedule:\n    - cron: "0 3 * * *"\njobs:\n  x:\n    uses: ./.github/workflows/r.yml\n' > "$W/c/c.yml"
ck "a reusable self-hosted workflow called only from a schedule passes" "$(chk "$W/c")" ok
printf 'name: c\non:\n  pull_request:\njobs:\n  x:\n    uses: ./.github/workflows/r.yml\n' > "$W/c/c.yml"
ck "mutation: a reusable self-hosted workflow called from pull_request is refused" "$([ "$(chk "$W/c")" != ok ] && echo refused)" refused
mkdir -p "$W/e"; printf 'name: e\non: push\njobs:\n  a:\n    runs-on: ubuntu-latest\n    env:\n    steps: [{run: "true"}]\n' > "$W/e/e.yml"
ck "mutation: an empty env mapping is caught" "$([ "$(emptyenv "$W/e")" != ok ] && echo caught)" caught
echo "selfhosted-triggers: passed $pass, failed $fail"; [ "$fail" -eq 0 ]
