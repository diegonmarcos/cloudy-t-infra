#!/bin/bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_ship_deploy_lanes.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2144 per-VM deploy lanes: the concurrency group and the CI WireGuard identity of every "Deploy -> <vm>" job.
#
# Why: all deploys shared ONE group (ship-wg-runner) because the runner reaches the fleet with ONE wg-public
# identity (health-runner): two runners on one WireGuard key evict each other at the hub. A VM may deploy in its
# own lane only with its OWN identity; so group and identity must be decided by one declaration
# (config.json native.ci_transport.lanes + profiles) and a lane must never run half provisioned.
#
# Asserted (and each assertion proven red by its own mutation):
#   1. cloud-ship-deploy-lane.sh: lanes off, mode wg0, a missing profile or a profile without key -> shared group,
#      no profile (gcp-proxy has none); lanes on + profile -> ship-deploy-<vm> + profile deploy-<vm>.
#   2. ship.yml deploy job: group `matrix.deploy_group || 'ship-wg-runner'`, queue max, never cancels, no
#      max-parallel (the group serialises, not the matrix), detect puts deploy_group/deploy_profile on every
#      matrix entry, the mesh step passes the profile, the newest-wins step gates the rest, actions: read.
#   3. cloud-ship-ci-mesh-bridge.sh (render-only seam): the shared identity keeps the whole wg-public subnet; a lane
#      takes its own client address and key, AllowedIPs = hub + target only (a hub lane adds the spokes it must
#      forward through), and DNATs only the target; an undeclared profile or a missing key refuses.
#   4. config.json: profile clients are distinct, are not health-runner, key path = <client>-public/privatekey,
#      vm = deploy-<vm>; lanes.enabled=true requires the consolidated data to declare every profile client with a
#      public key and a distinct address in the wg-public subnet.
set -u
ROOT="${GITHUB_WORKSPACE:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
export ROOT
command -v jq >/dev/null && command -v python3 >/dev/null || { echo "::error::needs jq and python3"; exit 1; }
python3 - "$ROOT" <<'PY'
import copy, json, os, re, shutil, subprocess, sys, tempfile, yaml
root = sys.argv[1]
fails = 0
passes = 0
def ck(name, ok, detail=""):
    global fails, passes
    if ok: passes += 1
    else: fails += 1
    print(("  ok   " if ok else "  FAIL ") + name + ("" if ok else "  (" + str(detail) + ")"))

LANE = f"{root}/1_cicd/src/scripts/cloud-ship-deploy-lane.sh"
BRIDGE = f"{root}/1_cicd/src/scripts/cloud-ship-ci-mesh-bridge.sh"
tmp = tempfile.mkdtemp()

def read(p): return open(p).read()
cfg_real = json.load(open(f"{root}/config.json"))

# ── 1. lane script ────────────────────────────────────────────────────────────────────────────────────
def lane(cfg, vm, script=LANE):
    p = f"{tmp}/cfg.json"; json.dump(cfg, open(p, "w"))
    r = subprocess.run(["bash", script, p, vm], capture_output=True, text=True)
    return (json.loads(r.stdout) if r.returncode == 0 and r.stdout.strip() else None), r.returncode

def on(cfg):
    c = copy.deepcopy(cfg); c["native"]["ci_transport"]["lanes"]["enabled"] = True; return c

def lane_checks(script):
    out = []
    shared = {"group": "ship-wg-runner", "profile": ""}
    for vm in ("oci-apps", "oci-analytics", "oci-mail"):
        out.append((f"lanes off: {vm} stays in ship-wg-runner", lane(cfg_real, vm, script)[0] == shared))
        out.append((f"lanes on: {vm} gets ship-deploy-{vm} + profile deploy-{vm}",
                    lane(on(cfg_real), vm, script)[0] == {"group": f"ship-deploy-{vm}", "profile": f"deploy-{vm}"}))
    out.append(("lanes on: gcp-proxy (no profile) stays shared", lane(on(cfg_real), "gcp-proxy", script)[0] == shared))
    w0 = on(cfg_real); w0["native"]["ci_transport"]["mode"] = "wg0"
    out.append(("mode wg0: no lanes even when enabled", lane(w0, "oci-apps", script)[0] == shared))
    nk = on(cfg_real); nk["native"]["ci_transport"]["profiles"]["deploy-oci-apps"]["key"] = ""
    out.append(("profile without key: shared", lane(nk, "oci-apps", script)[0] == shared))
    nc = on(cfg_real); nc["native"]["ci_transport"]["profiles"]["deploy-oci-apps"].pop("client")
    out.append(("profile without client: shared", lane(nc, "oci-apps", script)[0] == shared))
    nl = copy.deepcopy(cfg_real); nl["native"]["ci_transport"].pop("lanes")
    out.append(("no lanes block at all: shared", lane(nl, "oci-apps", script)[0] == shared))
    out.append(("unsafe vm name refused", lane(cfg_real, "oci-apps;x", script)[1] != 0))
    return out

def mutant_script(name, sub, pat, rep):
    p = f"{tmp}/lane-{name}.sh"; t = read(LANE); assert pat in t, name
    open(p, "w").write(t.replace(pat, rep)); return p

print("── lane script")
for n, ok in lane_checks(LANE): ck(n, ok)
for name, pat, rep in [
    ("ignore-enabled", '($t.lanes.enabled == true)', 'true'),
    ("ignore-mode", '($t.mode == "wg-public-bridge")', 'true'),
    ("ignore-profile", '(($t.profiles[$p].client // "") != "")', 'true'),
    ("ignore-key", '(($t.profiles[$p].key // "") != "")', 'true'),
    ("group-name", '("ship-deploy-" + $vm)', '$shared'),
]:
    bad = [n for n, ok in lane_checks(mutant_script(name, None, pat, rep)) if not ok]
    ck(f"mutant lane:{name} killed", bool(bad), "SURVIVED")

# ── 2. ship.yml ───────────────────────────────────────────────────────────────────────────────────────
def ship_checks(path, text=None):
    out = []
    text = text if text is not None else read(path)
    y = yaml.safe_load(text)
    d = y["jobs"]["deploy"]; c = d.get("concurrency") or {}
    out.append(("deploy group is matrix.deploy_group with the shared group as fallback",
                c.get("group") == "${{ matrix.deploy_group || 'ship-wg-runner' }}"))
    out.append(("deploy queues FIFO (queue: max) and never cancels", c.get("queue") == "max" and c.get("cancel-in-progress") is False))
    out.append(("no max-parallel on deploy (the group serialises, not the matrix)", "max-parallel" not in (d.get("strategy") or {})))
    out.append(("deploy can read Actions (newest-wins lists newer runs)", (d.get("permissions") or {}).get("actions") == "read"))
    det = yaml.safe_load(text)["jobs"]["detect"]
    mx = next(s for s in det["steps"] if s.get("id") == "matrix")["run"]
    out.append(("detect resolves the lane per VM with cloud-ship-deploy-lane.sh", "cloud-ship-deploy-lane.sh config.json" in mx))
    out.append(("detect puts deploy_group and deploy_profile on every matrix entry",
                'deploy_profile: ($lane_map[.vm].profile // "")' in mx and 'deploy_group: (if $rl != "" then ("ship-deploy-" + $rl) else ($lane_map[.vm].group // "ship-wg-runner") end)' in mx))
    # #2144 re-scoped by #2166: a leg that runs on a self-hosted ship runner (label set) has NO CI WireGuard identity to share,
    # so its group is ship-deploy-<label> (#2249: one leg at a time on the runner host); a hosted leg that still uses the shared identity (oci-apps) stays in ship-wg-runner
    out.append(("a leg with a runner label queues in ship-deploy-<runner label>, one at a time per runner host (#2249)", '"ship-deploy-" + $rl' in mx and 'if $rl != ""' in mx))
    out.append(("the shared group remains ONLY for legs without a label", mx.count('"ship-wg-runner"') >= 2 and 'else ($lane_map[.vm].group // "ship-wg-runner") end)' in mx))
    out.append(("a failed lane lookup falls back to the shared group", """'{"group":"ship-wg-runner","profile":""}'""" in mx))
    steps = d["steps"]; byid = {s.get("id"): s for s in steps if s.get("id")}
    out.append(("newest-wins step exists and runs after the checkout", "newest" in byid and
                steps.index(byid["newest"]) > next(i for i, s in enumerate(steps) if str(s.get("uses", "")).startswith("actions/checkout"))))
    out.append(("newest-wins runs the coalesce script on the built services",
                "cloud-ship-deploy-coalesce.sh" in byid["newest"]["run"] and "steps.built.outputs.dirs" in str(byid["newest"]["env"])))
    out.append(("mesh step passes the lane profile", "matrix.deploy_profile" in str((byid["mesh"].get("env") or {}).get("CI_TRANSPORT_PROFILE", ""))))
    ship = next(s for s in steps if s.get("name") == "Ship via cloud-builder")
    out.append(("Ship step deploys what newest-wins kept",
                "steps.newest.outputs.go" in ship["if"] and "steps.newest.outputs.dirs" in str(ship["env"]["CHANGED_DIRS"])))
    out.append(("mesh step is gated by newest-wins", "steps.newest.outputs.go" in byid["mesh"]["if"]))
    return out

print("── ship.yml (source)")
src = f"{root}/1_cicd/src/cicd/ship.yml"
for n, ok in ship_checks(src): ck(n, ok)
T = read(src)
def ymut(name, fn):
    y = yaml.safe_load(T); fn(y)
    # re-emit only structure the checks read: round-trip through yaml for dict mutants
    return name, yaml.safe_dump(y, sort_keys=False, width=10**6)
mutants = [
    ymut("group-literal", lambda y: y["jobs"]["deploy"]["concurrency"].update(group="ship-wg-runner")),
    ymut("group-no-fallback", lambda y: y["jobs"]["deploy"]["concurrency"].update(group="${{ matrix.deploy_group }}")),
    ymut("queue-removed", lambda y: y["jobs"]["deploy"]["concurrency"].pop("queue")),
    ymut("cancel-in-progress", lambda y: y["jobs"]["deploy"]["concurrency"].update({"cancel-in-progress": True})),
    ymut("max-parallel-back", lambda y: y["jobs"]["deploy"]["strategy"].update({"max-parallel": 1})),
    ymut("no-actions-read", lambda y: y["jobs"]["deploy"]["permissions"].pop("actions")),
    ("matrix-no-group", T.replace('deploy_group: (if $rl != "" then ("ship-deploy-" + $rl) else ($lane_map[.vm].group // "ship-wg-runner") end)', 'deploy_group: "ship-wg-runner"')),
    ("labelled-leg-shares-group", T.replace('if $rl != "" then ("ship-deploy-" + $rl)', 'if false then ("ship-deploy-" + $rl)')),
    ("labelled-leg-per-vm-again", T.replace('("ship-deploy-" + $rl)', '("ship-deploy-" + .vm)')),
    ("matrix-no-profile", T.replace('deploy_profile: ($lane_map[.vm].profile // "")', 'deploy_profile: ""')),
    ("no-lane-lookup", T.replace("cloud-ship-deploy-lane.sh config.json", "true config.json")),
    ymut("mesh-no-profile", lambda y: next(s for s in y["jobs"]["deploy"]["steps"] if s.get("id") == "mesh")["env"].pop("CI_TRANSPORT_PROFILE")),
    ymut("no-newest-step", lambda y: y["jobs"]["deploy"].update(steps=[s for s in y["jobs"]["deploy"]["steps"] if s.get("id") != "newest"])),
    ymut("ship-ignores-newest", lambda y: next(s for s in y["jobs"]["deploy"]["steps"] if s.get("name") == "Ship via cloud-builder")["env"].update(CHANGED_DIRS="${{ steps.built.outputs.dirs }}")),
]
for name, text in mutants:
    try: bad = [n for n, ok in ship_checks(None, text) if not ok]
    except Exception as e: bad = ["crash " + repr(e)]
    ck(f"mutant ship.yml:{name} killed", bool(bad), "SURVIVED")

# #2249: home-manager's import job keeps its per-VM group (no queue) and passes the runner-host disk preflight
def hm_ok(text):
    job = yaml.safe_load(text)["jobs"]["import"]; c = job.get("concurrency") or {}
    names = [s.get("name") for s in job["steps"]]
    runs = {s.get("name"): str(s.get("run", "")) for s in job["steps"]}
    try:
        order = names.index("Runner host disk preflight") < names.index("Download closure artifact") < names.index("Record runner host disk burst")
    except ValueError:
        return False
    return (c.get("group") == "ship-deploy-${{ matrix.vm }}" and "queue" not in c and c.get("cancel-in-progress") is False and order
            and "ship_runner_preflight " in runs["Runner host disk preflight"] and "ship_burst_start" in runs["Runner host disk preflight"]
            and "ship_burst_stop" in runs["Record runner host disk burst"])
HT = read(f"{root}/1_cicd/src/cicd/ship-home-manager.yml")
ck("hm import: per-VM group, disk preflight before the download, burst recorded", hm_ok(HT))
for name, pat, rep in [
    ("host-group", "group: ship-deploy-${{ matrix.vm }}", "group: ship-deploy-oci-apps-ship"),
    ("no-preflight", "ship_runner_preflight ", "true "),
    ("no-record", "ship_burst_stop", "true"),
]:
    assert pat in HT, name
    ck(f"mutant hm:{name} killed", not hm_ok(HT.replace(pat, rep)), "SURVIVED")

gh = f"{root}/.github/workflows/ship.yml"
if os.path.exists(gh):
    print("── ship.yml (deployed .github copy)")
    for n, ok in ship_checks(gh): ck(n, ok)

# ── 2b. lane probe (mesh-bridge-probe.yml) ─────────────────────────────────────────────────────────────
def probe_checks(text):
    out = []; y = yaml.safe_load(text)
    on_ = y.get("on") or y.get(True) or {}
    c = y.get("concurrency") or {}
    out.append(("probe takes a profile input", "profile" in ((on_.get("workflow_dispatch") or {}).get("inputs") or {})))
    out.append(("probe group: ship-<profile> for a lane, else the shared group; FIFO, never cancels",
                c.get("group") == "${{ inputs.profile != '' && format('ship-{0}', inputs.profile) || 'ship-wg-runner' }}"
                and c.get("queue") == "max" and c.get("cancel-in-progress") is False))
    st = next(s_ for s_ in y["jobs"]["probe"]["steps"] if s_.get("id") == "mesh")
    out.append(("probe passes the profile to the bridge", st["env"].get("CI_TRANSPORT_PROFILE") == "${{ inputs.profile }}"))
    # the probe's lane group must be the SAME name Ship gives that lane (ship-<profile> == ship-deploy-<vm>)
    lg = lane(on(cfg_real), "oci-apps")[0]
    out.append(("probe lane group name equals the Ship lane group", lg is not None and lg["group"] == "ship-" + lg["profile"]))
    return out
print("── lane probe")
PT = read(f"{root}/1_cicd/src/cicd/mesh-bridge-probe.yml")
for n, ok in probe_checks(PT): ck(n, ok)
for name, pat, rep in [
    ("group-shared", "${{ inputs.profile != '' && format('ship-{0}', inputs.profile) || 'ship-wg-runner' }}", "ship-wg-runner"),
    ("group-name", "format('ship-{0}', inputs.profile)", "format('probe-{0}', inputs.profile)"),
    ("no-profile-env", "CI_TRANSPORT_PROFILE: ${{ inputs.profile }}", "CI_TRANSPORT_X: ${{ inputs.profile }}"),
]:
    assert pat in PT, name
    bad = [n for n, ok in probe_checks(PT.replace(pat, rep)) if not ok]
    ck(f"mutant probe:{name} killed", bool(bad), "SURVIVED")

# ── 3. bridge (render-only seam) ──────────────────────────────────────────────────────────────────────
def mk_world():
    w = tempfile.mkdtemp(dir=tmp)
    cons = {"native": {
        "wireguard": {"subnet": "10.0.0.0/24", "hub_address": "10.0.0.1",
                      "peers": [{"name": "oci-analytics", "wg_ip": "10.0.0.4", "role": "hub"},
                                {"name": "oci-apps", "wg_ip": "10.0.0.6"}, {"name": "oci-mail", "wg_ip": "10.0.0.3"}]},
        "wireguard_public": {"subnet": "10.1.0.0/24",
            "peers": [{"name": "oci-analytics", "wg_ip": "10.1.0.1", "role": "hub", "wg_public_key": "HUBPUB=", "endpoint": "192.0.2.1:51821"},
                      {"name": "oci-mail", "wg_ip": "10.1.0.3"}, {"name": "oci-apps", "wg_ip": "10.1.0.4"}],
            "clients": {"health-runner": {"wg_ip": "10.1.0.11"}, "ci-deploy-oci-apps": {"wg_ip": "10.1.0.14"},
                        "ci-deploy-oci-analytics": {"wg_ip": "10.1.0.15"}, "ci-deploy-oci-mail": {"wg_ip": "10.1.0.16"}}}}}
    json.dump(cons, open(f"{w}/cons.json", "w"))
    json.dump(cfg_real, open(f"{w}/config.json", "w"))
    base = f"{w}/vault/{SD}/Providers/C_TOOLS-INFRA/c0-wireguard"
    for c in ("health-runner", "ci-deploy-oci-apps", "ci-deploy-oci-analytics", "ci-deploy-oci-mail"):
        os.makedirs(f"{base}/{c}-public"); open(f"{base}/{c}-public/privatekey", "w").write(f"KEY-{c}\n")
    return w

def render(w, profile=None, script=BRIDGE, cfg=None):
    if cfg is not None: json.dump(cfg, open(f"{w}/config.json", "w"))
    out = f"{w}/out.conf"
    if os.path.exists(out): os.remove(out)
    env = dict(os.environ, CLOUD_CONFIG_JSON=f"{w}/config.json", CLOUD_CONSOLIDATED_JSON=f"{w}/cons.json",
               VAULT_DIR=f"{w}/vault", MESH_BRIDGE_RENDER_ONLY=out, GITHUB_OUTPUT=f"{w}/gho")
    env.pop("CI_TRANSPORT_PROFILE", None)
    if profile: env["CI_TRANSPORT_PROFILE"] = profile
    r = subprocess.run(["bash", script], capture_output=True, text=True, env=env, cwd=w)
    conf = read(out) if os.path.exists(out) else ""
    kv = dict(re.findall(r"^(\w+) = (.*)$", conf, re.M))
    return r.returncode, kv, r.stdout + r.stderr

def bridge_checks(script):
    out = []; w = mk_world()
    rc, kv, _ = render(w, None, script)
    out.append(("shared identity: health-runner address, key and the whole wg-public subnet",
                rc == 0 and kv.get("Address") == "10.1.0.11/24" and kv.get("PrivateKey") == "KEY-health-runner" and kv.get("AllowedIPs") == "10.1.0.0/24"))
    rc, kv, _ = render(w, "deploy-oci-apps", script)
    out.append(("lane oci-apps: own address and key", rc == 0 and kv.get("Address") == "10.1.0.14/24" and kv.get("PrivateKey") == "KEY-ci-deploy-oci-apps"))
    out.append(("lane oci-apps: AllowedIPs = hub + target only", kv.get("AllowedIPs") == "10.1.0.1/32,10.1.0.4/32"))
    up = kv.get("PostUp", "")
    out.append(("lane oci-apps: DNATs only its own VM", "-d 10.0.0.6/32" in up and "10.0.0.3" not in up and "10.0.0.4/32" not in up))
    rc, kv, _ = render(w, "deploy-oci-mail", script)
    out.append(("lane oci-mail: target is oci-mail", rc == 0 and kv.get("AllowedIPs") == "10.1.0.1/32,10.1.0.3/32" and kv.get("PrivateKey") == "KEY-ci-deploy-oci-mail"))
    rc, kv, _ = render(w, "deploy-oci-analytics", script)
    al = set((kv.get("AllowedIPs") or "").split(","))
    out.append(("hub lane: hub + the spokes it forwards through, never the whole subnet",
                rc == 0 and al == {"10.1.0.1/32", "10.1.0.3/32", "10.1.0.4/32"} and kv.get("PrivateKey") == "KEY-ci-deploy-oci-analytics"))
    rc, _, log = render(w, "deploy-nope", script)
    out.append(("undeclared profile refuses and says why", rc != 0 and "is not declared" in log))
    os.remove(f"{w}/vault/{SD}/Providers/C_TOOLS-INFRA/c0-wireguard/ci-deploy-oci-apps-public/privatekey")
    rc, _, log = render(w, "deploy-oci-apps", script)
    out.append(("missing lane key refuses and says why (never falls back to another identity)", rc != 0 and "not in the vault checkout" in log))
    return out

print("── bridge")
for SD in ("Secrets", "Shared"):   # #2517 parity: the declared Shared/ key paths resolve under both vault layouts
    for n, ok in bridge_checks(BRIDGE): ck(f"{n} [{SD}/]", ok)
bt = read(BRIDGE)
def bmut(name, pat, rep):
    assert pat in bt, name
    p = f"{tmp}/bridge-{name}.sh"; open(p, "w").write(bt.replace(pat, rep)); return p
for name, pat, rep in [
    ("allowed-ignored", 'echo "AllowedIPs = $ALLOWED"', 'echo "AllowedIPs = $WGP_SUBNET"'),
    ("profile-ignored", 'if [ -n "$PROFILE" ]; then', 'if false; then'),
    ("pairs-not-filtered", "awk -v t=\"$TARGET_VM\" '$1 == t'", "cat"),
    ("hub-lane-no-spokes", 'ALLOWED="$ALLOWED,$sp/32"', ':'),
    ("no-key-check", '[ -n "$KEY_FILE" ] || { echo "::error::[mesh-bridge] private key of profile', 'true || { echo "::error::[mesh-bridge] private key of profile'),
    ("undeclared-profile-ok", """jq -e --arg p "$PROFILE" '.native.ci_transport.profiles[$p].client' "$CONFIG_JSON" >/dev/null 2>&1 \\""", 'true \\'),
    ("lane-key-from-shared-identity", 'for c in "$VAULT_DIR/$PKEY_REL" "$VAULT_DIR/$SD/Providers/$PKEY_REL"; do', 'for c in "$VAULT_DIR/$KEY_REL" "$VAULT_DIR/$SD/Providers/$KEY_REL" "$VAULT_DIR/$PKEY_REL"; do'),
    ("target-hub-fallback", 'if [ "$TARGET_WGP" != "$HUB_IP" ]; then', 'if true; then'),
]:
    bad = [n for n, ok in bridge_checks(bmut(name, pat, rep)) if not ok]
    ck(f"mutant bridge:{name} killed", bool(bad), "SURVIVED")

# ── 4. declaration ────────────────────────────────────────────────────────────────────────────────────
def decl_checks(cfg, cons=None):
    out = []; t = cfg["native"]["ci_transport"]
    pr = {k: v for k, v in (t.get("profiles") or {}).items() if isinstance(v, dict) and k.startswith("deploy-")}   # lanes only: _doc and other jobs' profiles (sec-data) are not lanes
    out.append(("lanes block declares enabled as a boolean", isinstance((t.get("lanes") or {}).get("enabled"), bool)))
    out.append(("at least the three reachable VMs have a profile", {"deploy-oci-apps", "deploy-oci-analytics", "deploy-oci-mail"} <= set(pr)))
    cl = [p.get("client") for p in pr.values()]
    out.append(("profile clients are distinct", len(cl) == len(set(cl))))
    out.append(("no lane shares the health-runner identity", t.get("client") not in cl))
    out.append(("every deploy- profile: key = <client>-public/privatekey, vm matches the name",
                all(p.get("key", "").endswith(f"/c0-wireguard/{p.get('client')}-public/privatekey") and f"deploy-{p.get('vm')}" == k
                    for k, p in pr.items())))
    out.append(("every lane key is a distinct vault path", len({p.get("key") for p in pr.values()}) == len(pr)))
    out.append(("no lane takes its key from a CI secret (the fetch-vault checkout carries it)", all("key_env" not in p for p in pr.values())))
    if (t.get("lanes") or {}).get("enabled") is True:
        cc = ((cons or {}).get("native", {}).get("wireguard_public", {}).get("clients")) or {}
        ips = [cc.get(c, {}).get("wg_ip") for c in cl]
        out.append(("lanes enabled: every lane client is declared in the consolidated data with its own address",
                    all(ips) and len(set(ips)) == len(ips) and all(i.startswith("10.1.0.") for i in ips)))
        out.append(("lanes enabled: every lane client carries a public key", all(cc.get(c, {}).get("wg_public_key") for c in cl)))
    return out
print("── declaration")
cons_real_p = f"{root}/1_cloud-configs/dist/_cloud-data-consolidated.json"
cons_real = json.load(open(cons_real_p)) if os.path.exists(cons_real_p) else None
for n, ok in decl_checks(cfg_real, cons_real): ck(n, ok)
def dm(name, fn, cons=None):
    c = copy.deepcopy(cfg_real); fn(c)
    bad = [n for n, ok in decl_checks(c, cons) if not ok]
    ck(f"mutant decl:{name} killed", bool(bad), "SURVIVED")
P = lambda c: c["native"]["ci_transport"]["profiles"]
dm("duplicate-client", lambda c: P(c)["deploy-oci-mail"].update(client="ci-deploy-oci-apps"))
dm("shares-health-runner", lambda c: P(c)["deploy-oci-mail"].update(client="health-runner", key=P(c)["deploy-oci-mail"]["key"]))
dm("key-mismatch", lambda c: P(c)["deploy-oci-apps"].update(key="Shared/x/privatekey"))
dm("vm-mismatch", lambda c: P(c)["deploy-oci-apps"].update(vm="oci-mail"))
dm("missing-profile", lambda c: P(c).pop("deploy-oci-mail"))
dm("enabled-without-consolidated", lambda c: c["native"]["ci_transport"]["lanes"].update(enabled=True), cons={"native": {"wireguard_public": {"clients": {}}}})
dm("enabled-no-pubkey", lambda c: c["native"]["ci_transport"]["lanes"].update(enabled=True),
   cons={"native": {"wireguard_public": {"clients": {f"ci-deploy-{v}": {"wg_ip": f"10.1.0.{i}"} for v, i in (("oci-apps", 14), ("oci-analytics", 15), ("oci-mail", 16))}}}})
dm("enabled-duplicate-address", lambda c: c["native"]["ci_transport"]["lanes"].update(enabled=True),
   cons={"native": {"wireguard_public": {"clients": {f"ci-deploy-{v}": {"wg_ip": "10.1.0.14", "wg_public_key": "k"} for v in ("oci-apps", "oci-analytics", "oci-mail")}}}})
dm("not-boolean", lambda c: c["native"]["ci_transport"]["lanes"].update(enabled="yes"))

shutil.rmtree(tmp, ignore_errors=True)
print(f"\n  passed {passes}, failed {fails}")
sys.exit(1 if fails else 0)
PY
