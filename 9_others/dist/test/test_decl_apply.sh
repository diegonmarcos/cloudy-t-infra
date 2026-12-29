#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_decl_apply.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# Test: the C3 app's declaration commit path (#2468): cloud-decl-apply.py refuses a non-allowlisted path, a stale base_sha
# and a delete; a DNS commit never auto-applies (terraform hold, delete refusal, mesh ship hold, no dispatch from the
# commit workflow). Every refusal is then re-run against a mutant that removes it, which must turn the check red.
set -eu
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
python3 -I - "$REPO_ROOT" <<'PY'
import json, os, shutil, subprocess, sys, tempfile, types

ROOT = sys.argv[1]
S = ROOT + "/1_cicd/src/scripts/"
read = lambda p: open(p).read()
SRC = {n: read(S + n) for n in ("cloud-decl-apply.py", "cloud-ship-terraform-deploy-apply.sh", "cloud-ship-guard-auth-plane.sh", "cloud-ship-reconcile-reship.sh")}
WF = read(ROOT + "/1_cicd/src/cicd/decl-apply-dns.yml")
ENV = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t", GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@t", GIT_CONFIG_GLOBAL="/dev/null")
os.environ.update(ENV)

def sh(d, *a, **k):
    return subprocess.run(a, cwd=d, check=True, capture_output=True, text=True, **k).stdout

def put(d, rel, text, mode=None):
    p = os.path.join(d, rel)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    open(p, "w").write(text)
    if mode:
        os.chmod(p, mode)

def repo(files):
    d = tempfile.mkdtemp()
    for rel, text in files.items():
        put(d, rel, text)
    sh(d, "git", "init", "-q", "-b", "main")
    sh(d, "git", "add", "-A")
    sh(d, "git", "commit", "-qm", "base")
    return d, sh(d, "git", "rev-parse", "HEAD").strip()

HICKORY = json.dumps({"dns": {"zones": ["mesh.example.com"], "forwarders": ["1.1.1.1"], "listen_ipv4": "10.0.0.1", "records": {"mesh.example.com": [
    {"name": "a", "type": "A", "value": "10.0.0.2"}, {"name": "b", "type": "A", "value": "10.0.0.3"}]}}}, indent=2) + "\n"
CADDY = json.dumps({"caddy_config": {"edge_auth": {"public_open": [{"host": "auth.example.com", "scope": "host", "reason": "the identity provider"}]}}}, indent=2) + "\n"
SVC = json.dumps({"proxy": {"primary": {"domain": "w.example.com", "auth": "two_factor"}}}, indent=2) + "\n"
MESHY = {"infra-net_hickory-dns/build.json": HICKORY, "infra-sec_caddy/build.json": CADDY, "user-x_web/build.json": SVC}
op = lambda o, k, **f: {"op": o, "key": k, "fields": f}
SET = [op("record_set", "hickory:mesh.example.com:1", value="10.0.0.9")]

def load(src):
    m = types.ModuleType("decl")
    exec(compile(src, "cloud-decl-apply.py", "exec"), m.__dict__)
    return m

def refused(m, needle, target, d, base, ops, **k):
    """True when the run is refused for [needle]; the tree is restored either way."""
    try:
        m.run(target, d, base, "t1", json.dumps(ops), **k)
        return False
    except m.Refused as e:
        return needle in str(e)
    finally:
        sh(d, "git", "checkout", "-q", "--", ".")
        sh(d, "git", "clean", "-qfd")

# ── the three refusals ──
def non_allowlisted(src):
    d, base = repo(MESHY)
    m = load(src)
    return refused(m, "non-allowlisted path", "dns-mesh", d, base, SET, after_plan=lambda: put(d, "_shared/evil.sh", "x\n"))

def stale_base(src):
    d, base = repo(MESHY)
    put(d, "infra-net_hickory-dns/build.json", HICKORY.replace('"b"', '"c"'))
    sh(d, "git", "commit", "-qam", "moved")
    m = load(src)
    ok = refused(m, "stale base_sha", "dns-mesh", d, base, SET) and refused(m, "stale base_sha", "dns-mesh", d, "0" * 40, SET)
    # a commit that leaves the declarations alone does not make the base stale
    head = sh(d, "git", "rev-parse", "HEAD").strip()
    put(d, "other", "x\n"); sh(d, "git", "add", "-A"); sh(d, "git", "commit", "-qm", "bot")
    return ok and m.run("dns-mesh", d, head, "t1", json.dumps(SET)) == ["infra-net_hickory-dns/build.json", "infra-net_hickory-dns/dns-apply-pending"]

def delete(src):
    d, base = repo(MESHY)
    m = load(src)
    return refused(m, "delete refused", "dns-mesh", d, base, [op("record_delete", "hickory:mesh.example.com:0")]) and \
        refused(m, "delete refused", "caddy", d, base, [op("gate_delete", "gate:public_open:0")])

def mutant(src, a, b):
    assert src.count(a) == 1, "mutation anchor missing: " + a
    return src.replace(a, b)

PY_MUTANTS = [
    (non_allowlisted, "raise Refused(\"non-allowlisted path: %s\" % p)", "pass"),
    (stale_base, "        if git(root, \"diff\", \"--quiet\", base, \"HEAD\", \"--\", f).returncode:", "        if False:"),
    (delete, "        if \"delete\" in o[\"op\"] or \"remove\" in o[\"op\"]:", "        if False:"),
]
for check, a, b in PY_MUTANTS:
    assert check(SRC["cloud-decl-apply.py"]), check.__name__ + " is not refused"
    assert not check(mutant(SRC["cloud-decl-apply.py"], a, b)), check.__name__ + ": the mutant passes"
    print("ok   refused, mutant red:", check.__name__)

# ── what it writes and what it validates ──
m = load(SRC["cloud-decl-apply.py"])
d, base = repo(MESHY)
m.run("dns-mesh", d, base, "t1", json.dumps([op("record_add", "hickory:mesh.example.com", name="n", type="A", value="10.0.0.7")] + SET))
recs = json.loads(read(d + "/infra-net_hickory-dns/build.json"))["dns"]["records"]["mesh.example.com"]
assert [(r["name"], r["value"]) for r in recs] == [("n", "10.0.0.7"), ("a", "10.0.0.2"), ("b", "10.0.0.9")], recs
assert sh(d, "git", "diff", "--numstat").split()[:2] == ["6", "1"], "the diff is more than the change"
sh(d, "git", "checkout", "-q", "--", "."); sh(d, "git", "clean", "-qfd")
assert refused(m, "public address", "dns-mesh", d, base, [op("record_set", "hickory:mesh.example.com:0", value="8.8.8.8")])
open_it = op("route_set", "route:w.example.com", auth="none")
assert refused(m, "ungated public route", "caddy", d, base, [open_it])
files = m.run("caddy", d, base, "t1", json.dumps([open_it, op("gate_add", "public_open", host="w.example.com", reason="deliberately anonymous")]))
assert files == ["infra-sec_caddy/build.json", "user-x_web/build.json"], files
sh(d, "git", "checkout", "-q", "--", ".")
assert refused(m, "not allowed", "caddy", d, base, SET)
print("ok   writes the asked change only; mesh and gate validation hold")

# ── public DNS: the commit writes src, dist and the marker ──
CF = json.dumps({"domain": "example.com", "proxy_ip": "203.0.113.9", "dns_records": {"a_records": [{"name": "w", "proxied": False, "ttl": 300, "comment": None}],
    "cname_records": [{"key": "k", "name": "c", "content": "example.com", "proxied": True, "ttl": 1, "comment": "x"}]}}, indent=2) + "\n"
INFRA = {"c_vps/ba-clo_cloudflare/src/terraform.json": CF, "c_vps/ba-clo_cloudflare/dist/terraform.json": CF}
for f in ("inject-header.sh", "generated-header.json"):
    INFRA["9_others/src/" + f] = read(ROOT + "/9_others/src/" + f)
d, base = repo(INFRA)
files = m.run("dns-public", d, base, "t1", json.dumps([op("record_set", "cloudflare:cname_records:0", ttl="300", content="w.example.com")]))
assert files == ["c_vps/ba-clo_cloudflare/dist/terraform.json", "c_vps/ba-clo_cloudflare/dns-apply-pending", "c_vps/ba-clo_cloudflare/src/terraform.json"], files
print("ok   dns-public writes src, dist and the pending marker")

# ── DNS never auto-applies: the real apply script against a stub terraform ──
TF = '#!/bin/sh\ncase "$1" in show) echo "$PLAN_SUMMARY";; apply) touch "$APPLIED"; echo "{}" > terraform.tfstate;; esac\n'
SOPS = '#!/bin/sh\ncase "$1" in -d) echo "{}";; esac\n'
def apply(script, event, confirm="", plan="Plan: 0 to add, 1 to change, 0 to destroy."):
    d, _ = repo({"c_vps/ba-clo_cloudflare/src/terraform.json": "{}\n", "c_vps/ba-clo_cloudflare/src/terraform.tfstate.enc": "{}\n",
                 "c_vps/ba-clo_cloudflare/dns-apply-pending": "p\n"})
    origin = tempfile.mkdtemp()
    sh(origin, "git", "init", "-q", "--bare", "-b", "main")
    sh(d, "git", "remote", "add", "origin", origin); sh(d, "git", "push", "-q", "origin", "main")
    b = tempfile.mkdtemp()
    put(b, "terraform", TF, 0o755); put(b, "sops", SOPS, 0o755); put(b, "s.sh", script)
    env = dict(ENV, PATH=b + ":" + os.environ["PATH"], HOME=b, GITHUB_WORKSPACE=d, EVENT_NAME=event, CHANGES_CLOUDFLARE="true",
               CONFIRM_DNS_APPLY=confirm, PLAN_SUMMARY=plan, APPLIED=b + "/applied")
    subprocess.run(["bash", b + "/s.sh", "cloudflare" if event == "workflow_dispatch" else ""], cwd=d, env=env, capture_output=True, text=True)
    pending = "dns-apply-pending" in sh(origin, "git", "ls-tree", "-r", "--name-only", "main")
    return os.path.exists(b + "/applied"), pending

def never_auto(script):
    return all(apply(script, e, c) == (False, True) for e, c in (("push", ""), ("workflow_run", ""), ("repository_dispatch", ""),
                                                               ("workflow_dispatch", ""), ("workflow_dispatch", "false"), ("push", "true")))
def destroy_refused(script):
    return all(apply(script, "workflow_dispatch", "true", p) == (False, True) for p in
               ("Plan: 1 to add, 0 to change, 1 to destroy.", "Plan: 0 to add, 0 to change, 10 to destroy.", "garbled"))
A = SRC["cloud-ship-terraform-deploy-apply.sh"]
assert never_auto(A), "a pending DNS change applied without confirm_dns_apply"
assert not never_auto(mutant(A, '    elif [ -f "$REPO_ROOT/$DNS_PENDING" ]; then', "    elif false; then")), "hold mutant passes"
assert destroy_refused(A), "a confirmed apply took a destroy"
assert not destroy_refused(mutant(A, "if ! terraform show -no-color tfplan | grep", "if false && terraform show -no-color tfplan | grep")), "destroy mutant passes"
assert apply(A, "workflow_dispatch", "true") == (True, False), "the confirmed apply did not run or left the marker"
print("ok   DNS never auto-applies; confirmed apply refuses destroy and clears the marker (mutants red)")

# ── the commit workflow cannot trigger or dispatch an apply ──
def inert(wf):
    body = "\n".join(l for l in wf.split("\njobs:", 1)[1].splitlines() if not l.strip().startswith(("#", 'echo "', '{ echo', 'echo "Apply')))
    return not any(x in body for x in ("secrets.", "token:", "/dispatches", "gh workflow", "gh api", "uses: ./")) and "git push origin HEAD:main" in body
assert inert(WF), "decl-apply-dns.yml can start another workflow"
assert not inert(mutant(WF, "          git push origin HEAD:main ||", "          gh workflow run ship-terraform.yml\n          git push origin HEAD:main ||")), "dispatch mutant passes"
assert not inert(mutant(WF, "          ref: main\n", "          ref: main\n          token: ${{ secrets.PAT }}\n")), "token mutant passes"
print("ok   the commit is pushed with GITHUB_TOKEN and dispatches nothing")

# ── mesh DNS: the marker holds hickory out of every automatic Ship and reconcile ──
def held(script):
    w = tempfile.mkdtemp()
    put(w, "sol/infra-net_hickory-dns/dns-apply-pending", "p\n"); put(w, "g.sh", script)
    def run(mode):
        env = dict(ENV, SHIP_SOLUTIONS=w + "/sol", SHIP_CANDIDATES="infra-net_hickory-dns user-x", SHIP_DIRECT="infra-net_hickory-dns")
        return subprocess.run(["bash", w + "/g.sh", mode], cwd=ROOT, env=env, capture_output=True, text=True).stdout.split()
    return run("auto") == ["user-x"] and run("explicit") == ["infra-net_hickory-dns", "user-x"]
G = SRC["cloud-ship-guard-auth-plane.sh"]
assert held(G), "a pending mesh DNS change ships automatically"
assert not held(mutant(G, '[ "$MODE" = auto ] && [ -f', "false && [ -f")), "ship hold mutant passes"
assert 'grep -vxF "$d"' in SRC["cloud-ship-reconcile-reship.sh"] and "$d/dns-apply-pending" in SRC["cloud-ship-reconcile-reship.sh"]
print("ok   a pending mesh DNS change is held from automatic Ships (mutant red)")
PY
echo "test_decl_apply: PASS"
