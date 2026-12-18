#!/usr/bin/env python3
"""#2063 free-tier guard for the GCP declarations (c_vps/vps_gcloud/src/terraform.json + main.tf).

The project must stay inside the GCP Always Free tier. CI fails when the declarations allow billable resources:
  - Cloud Run: min_instances > 0, cpu_throttling off (instance-based billing), max_instances missing (unbounded)
    or above free_tier.cloud_run_max_instances_cap, cpu / memory above the declared caps
  - Compute: a machine type outside free_tier.free_machine_types (unless listed in free_tier.exceptions with a
    ticket), a region outside the free regions, a non pd-standard disk or more than 30 GB, any gpu / accelerator
  - Billing: the 1 EUR budget (budget_free_tier) missing or above 1
  - Audit: Vertex AI Data Access logs undeclared
  - Removals (absent): Vertex AI API (aiplatform.googleapis.com), Gemini API (generativelanguage.googleapis.com, #2123)
    and roles/aiplatform.user on diego-cli must stay
    declared absent, every entry phase adopt|deleted, the API removal must disable on destroy, nothing in main.tf
    may enable either API, and the live guard workflow gcp-free-tier-live.yml must exist and run hourly (owner approval
    2026-12-09; hourly since #2123)
  - main.tf: the Cloud Run defaults must stay min 0 / max bounded / cpu_idle true
Every check is then proven red by its own mutation (a guard that cannot fail is not a guard).
  python3 c_vps/vps_gcloud/test/test-free-tier.py [terraform.json] [main.tf]
"""
import copy, json, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "src", "terraform.json")
TF = sys.argv[2] if len(sys.argv) > 2 else os.path.join(HERE, "..", "src", "main.tf")
LIVE = os.path.join(HERE, "..", "..", "..", "1_cicd", "src", "cicd", "gcp-free-tier-live.yml")


def gib(mem):
    m = re.fullmatch(r"(\d+(?:\.\d+)?)(Mi|Gi)", str(mem))
    if not m:
        return None
    return float(m.group(1)) / (1024 if m.group(2) == "Mi" else 1)


def check(cfg, tf):
    bad = []
    ft = cfg.get("free_tier")
    if not isinstance(ft, dict):
        return ["free_tier block missing"]
    cap = ft.get("cloud_run_max_instances_cap", 0)
    max_cpu = float(ft.get("cloud_run_max_cpu", 0))
    max_mem = float(ft.get("cloud_run_max_memory_gib", 0))
    free_types = set(ft.get("free_machine_types", []))
    free_regions = set(ft.get("free_regions", []))
    exc = {(e.get("name"), e.get("value")) for e in ft.get("exceptions", [])
           if e.get("kind") == "machine_type" and re.fullmatch(r"#\d+", str(e.get("ticket", "")))}

    for s in cfg.get("cloud_run_services", []):
        n = s.get("name", "?")
        if s.get("min_instances", 0) != 0:
            bad.append("%s: min_instances %r > 0 (always-on billing)" % (n, s.get("min_instances")))
        if s.get("cpu_throttling") is not True:
            bad.append("%s: cpu_throttling must be true (off = instance-based billing)" % n)
        mx = s.get("max_instances")
        if not isinstance(mx, int) or mx < 1:
            bad.append("%s: max_instances missing or invalid (unbounded service)" % n)
        elif mx > cap:
            bad.append("%s: max_instances %d above cap %d" % (n, mx, cap))
        try:
            if float(s.get("cpu")) > max_cpu:
                bad.append("%s: cpu %s above cap %s" % (n, s.get("cpu"), max_cpu))
        except (TypeError, ValueError):
            bad.append("%s: cpu %r unparsable" % (n, s.get("cpu")))
        g = gib(s.get("memory"))
        if g is None or g > max_mem:
            bad.append("%s: memory %r above cap %sGi or unparsable" % (n, s.get("memory"), max_mem))
        if s.get("gpu") or s.get("accelerator") or s.get("gpu_type"):
            bad.append("%s: GPU/accelerator on Cloud Run" % n)

    zone_region = cfg.get("provider", {}).get("region")
    if zone_region not in free_regions:
        bad.append("provider region %r not a free-tier region" % zone_region)
    disk_total = 0
    for i in cfg.get("instances", []):
        n = i.get("name", "?")
        mt = i.get("machine_type")
        if mt not in free_types and (n, mt) not in exc:
            bad.append("%s: machine type %s is not free tier (no ticketed exception)" % (n, mt))
        if i.get("gpu") is not None or i.get("accelerator") or i.get("guest_accelerator"):
            bad.append("%s: GPU/accelerator declared" % n)
        if i.get("disk_type", "pd-standard") != "pd-standard":
            bad.append("%s: disk type %s is not free tier" % (n, i.get("disk_type")))
        disk_total += int(i.get("disk_size_gb", 0))
    if disk_total > ft.get("limits_per_month", {}).get("pd_standard_gb", 30):
        bad.append("pd-standard total %d GB above the free 30 GB" % disk_total)

    b = cfg.get("budget_free_tier")
    if not isinstance(b, dict) or float(b.get("amount", 1e9)) > 1 or not b.get("thresholds"):
        bad.append("budget_free_tier (<= 1 EUR with thresholds) missing")

    al = {a.get("service"): set(a.get("log_types", [])) for a in cfg.get("audit_logs", [])}
    if not {"DATA_READ", "DATA_WRITE"} <= al.get("aiplatform.googleapis.com", set()):
        bad.append("Vertex AI Data Access audit logs (aiplatform DATA_READ+DATA_WRITE) undeclared")

    ab = cfg.get("absent") if isinstance(cfg.get("absent"), dict) else {}
    for kind in ("budgets", "iam_members", "apis", "firewalls"):
        for e in ab.get(kind, []):
            if e.get("phase") not in ("adopt", "deleted"):
                bad.append("absent.%s entry %r: phase must be adopt or deleted" % (kind, e.get("id") or e.get("role") or e.get("service") or e.get("name")))
    for f in ab.get("firewalls", []):
        if f.get("name") in {r.get("name") for r in cfg.get("firewall_rules", [])}:
            bad.append("absent.firewalls %r is also declared in firewall_rules" % f.get("name"))
    if not any("3389" in [str(p) for p in f.get("ports", [])] for f in ab.get("firewalls", [])):
        bad.append("absent.firewalls: the RDP 3389 rule (default-allow-rdp) no longer declared removed")
    if any("3389" in [str(p) for p in r.get("ports", [])] for r in cfg.get("firewall_rules", [])):
        bad.append("firewall_rules opens RDP 3389")
    cli = "serviceAccount:diego-cli@"
    if not any(m.get("role") == "roles/owner" and str(m.get("member", "")).startswith(cli) for m in ab.get("iam_members", [])):
        bad.append("absent.iam_members: roles/owner on diego-cli no longer declared removed")
    for g in cfg.get("iam_grants", []):
        for r in g.get("roles", []):
            if r in ("roles/owner", "roles/editor"):
                bad.append("iam_grants: %s grants %s (least privilege)" % (g.get("member"), r))
    if not any(str(g.get("member", "")).startswith(cli) and g.get("roles") for g in cfg.get("iam_grants", [])):
        bad.append("iam_grants: diego-cli has no declared roles (removing owner would lock CI out)")
    if not re.search(r'resource "google_project_iam_member" "absent" \{[^}]*depends_on\s*=\s*\[google_project_iam_member\.grants\]', tf):
        bad.append("main.tf: google_project_iam_member.absent must depend on .grants")
    if "aiplatform.googleapis.com" not in {a.get("service") for a in ab.get("apis", [])}:
        bad.append("absent.apis: Vertex AI API (aiplatform.googleapis.com) no longer declared off")
    if not any(m.get("role") == "roles/aiplatform.user" and str(m.get("member", "")).startswith("serviceAccount:diego-cli@")
               for m in ab.get("iam_members", [])):
        bad.append("absent.iam_members: roles/aiplatform.user on diego-cli no longer declared removed")
    if not re.search(r'resource "google_project_service" "absent" \{[^}]*disable_on_destroy\s*=\s*true', tf):
        bad.append("main.tf: google_project_service.absent missing or not disable_on_destroy = true")
    if re.search(r'service\s*=\s*"aiplatform\.googleapis\.com"', tf):
        bad.append("main.tf: a resource enables aiplatform.googleapis.com")
    if "generativelanguage.googleapis.com" not in {a.get("service") for a in ab.get("apis", [])}:
        bad.append("absent.apis: Gemini API (generativelanguage.googleapis.com) no longer declared off (#2123)")
    if re.search(r'service\s*=\s*"generativelanguage\.googleapis\.com"', tf):
        bad.append("main.tf: a resource enables generativelanguage.googleapis.com (#2123)")
    if os.path.isfile(LIVE) and not re.search(r'cron:\s*"\d+ \* \* \* \*"', open(LIVE).read()):
        bad.append("live guard %s must run at least hourly (#2123)" % os.path.relpath(LIVE))
    if not os.path.isfile(LIVE):
        bad.append("live guard workflow %s missing" % os.path.relpath(LIVE))

    repos = cfg.get("artifact_registry_repos", [])
    if "antigravity-repo" not in {r.get("repository_id") for r in repos}:
        bad.append("artifact_registry_repos: antigravity-repo cleanup policy undeclared (2.72 GB vs 0.5 GB free)")
    for r in repos:
        c = r.get("cleanup") or {}
        if not (isinstance(c.get("keep_recent"), int) and c["keep_recent"] >= 1 and isinstance(c.get("delete_older_than_days"), int)):
            bad.append("artifact_registry_repos %s: cleanup needs keep_recent >= 1 and delete_older_than_days" % r.get("repository_id"))
    if not re.search(r'resource "google_artifact_registry_repository" "standard" \{.*?prevent_destroy\s*=\s*true', tf, re.S):
        bad.append("main.tf: google_artifact_registry_repository.standard without prevent_destroy = true")

    if "min_instance_count = try(each.value.min_instances, 0)" not in tf:
        bad.append("main.tf: Cloud Run min_instance_count default is not 0")
    if not re.search(r"max_instance_count\s*=\s*try\(each\.value\.max_instances,\s*[12]\)", tf):
        bad.append("main.tf: Cloud Run max_instance_count default missing or unbounded")
    if "cpu_idle          = try(each.value.cpu_throttling, true)" not in tf:
        bad.append("main.tf: Cloud Run cpu_idle default is not true")
    if re.search(r"guest_accelerator\s*\{", tf) and "local.instances_with_gpu" not in tf:
        bad.append("main.tf: guest_accelerator not gated on a declared gpu")
    if re.search(r"\bgpu\s*=\s*\{|nvidia-|accelerator_type\s*=\s*\"", tf):
        bad.append("main.tf: hardcoded GPU/accelerator")
    return bad


def check_live_modes(txt):
    """#2170: the live guard has two distinct red failure modes with their own alert titles."""
    bad = []
    if "GCP free-tier CANNOT VERIFY" not in txt:
        bad.append("live guard: no 'GCP free-tier CANNOT VERIFY' alert title")
    if "GCP free-tier DRIFT" not in txt:
        bad.append("live guard: no 'GCP free-tier DRIFT' alert title")
    if not re.search(r"- name: Authenticate GCP\n\s+id: auth\n\s+continue-on-error: true", txt):
        bad.append("live guard: auth step must be id auth + continue-on-error so an auth failure is reported as cannot verify")
    m = re.search(r"if: \$\{\{ steps\.auth\.outcome != 'success' \}\}\n\s+run: \|\n(.*?)\n      - ", txt, re.S)
    if not m or "CANNOT VERIFY" not in m.group(1) or "exit 1" not in m.group(1) or "DRIFT" in m.group(1):
        bad.append("live guard: the auth-failure step must say CANNOT VERIFY, never DRIFT, and exit 1 (stay red)")
    if re.search(r"::error::", txt):
        bad.append("live guard: untitled ::error:: left, every alert must carry one of the two titles")
    if txt.count("unverified \"") < 5:
        bad.append("live guard: gcloud reads must route a failure to unverified (cannot verify), not to a bare set -e exit")
    if "title=GCP free-tier DRIFT::$1" not in txt or "|| unverified" not in txt:
        bad.append("live guard: fail() must carry the DRIFT title and reads must use || unverified")
    if re.search(r"unverified\(\) \{[^}]*DRIFT", txt):
        bad.append("live guard: unverified() must not use the DRIFT title")
    return bad


def live_mutations(txt):
    return {
        "live: auth step not continue-on-error": txt.replace("        continue-on-error: true\n", "", 1),
        "live: CANNOT VERIFY title removed": txt.replace("GCP free-tier CANNOT VERIFY", "GCP free-tier PROBLEM"),
        "live: DRIFT title removed": txt.replace("GCP free-tier DRIFT", "GCP free-tier PROBLEM"),
        "live: auth failure reported as drift": txt.replace("title=GCP free-tier CANNOT VERIFY::authentication", "title=GCP free-tier DRIFT::authentication"),
        "live: auth-failure step exits 0": txt.replace("Check the GCP_SA_KEY secret and the diego-cli service account.\"\n          exit 1", "Check the GCP_SA_KEY secret and the diego-cli service account.\"\n          exit 0"),
        "live: services list not guarded": txt.replace("|| unverified \"gcloud services list\"", ""),
        "live: untitled error": txt + "\n  echo \"::error::x\"\n",
    }


def mutations(cfg, tf):
    def m(f, on_tf=False):
        c, t = copy.deepcopy(cfg), tf
        if on_tf:
            t = f(t)
        else:
            f(c)
        return c, t

    def svc(c, name):
        return next(s for s in c["cloud_run_services"] if s["name"] == name)

    return {
        "agy min 1 (the Nov 2026 bill)": m(lambda c: svc(c, "agy").__setitem__("min_instances", 1)),
        "agy cpu throttling off": m(lambda c: svc(c, "agy").__setitem__("cpu_throttling", False)),
        "throttling key removed": m(lambda c: svc(c, "languagetool").pop("cpu_throttling")),
        "unbounded service (no max)": m(lambda c: svc(c, "scrappers-api").pop("max_instances")),
        "max_instances 10": m(lambda c: svc(c, "capital-stack-finterminal-web").__setitem__("max_instances", 10)),
        "cpu 4": m(lambda c: svc(c, "cloudy-ai-embeddings-api").__setitem__("cpu", "4")),
        "memory 16Gi": m(lambda c: svc(c, "cloudy-ai-embeddings-api").__setitem__("memory", "16Gi")),
        "Cloud Run GPU": m(lambda c: svc(c, "languagetool").__setitem__("gpu", {"type": "nvidia-l4"})),
        "VM e2-medium": m(lambda c: c["instances"][0].__setitem__("machine_type", "e2-medium")),
        "exception without ticket": m(lambda c: c["free_tier"]["exceptions"][0].__setitem__("ticket", "")),
        "new non-free VM": m(lambda c: c["instances"].append(dict(c["instances"][0], name="x", machine_type="n2-standard-2"))),
        "VM GPU": m(lambda c: c["instances"][0].__setitem__("gpu", {"type": "nvidia-tesla-t4", "count": 1})),
        "VM accelerator key": m(lambda c: c["instances"][0].__setitem__("guest_accelerator", [{"type": "t4"}])),
        "pd-ssd disk": m(lambda c: c["instances"][0].__setitem__("disk_type", "pd-ssd")),
        "disk 50 GB": m(lambda c: c["instances"][0].__setitem__("disk_size_gb", 50)),
        "paid region": m(lambda c: c["provider"].__setitem__("region", "europe-west1")),
        "1 EUR budget removed": m(lambda c: c.pop("budget_free_tier")),
        "budget 30 EUR": m(lambda c: c["budget_free_tier"].__setitem__("amount", 30)),
        "vertex audit removed": m(lambda c: c.__setitem__("audit_logs", [])),
        "free_tier block removed": m(lambda c: c.pop("free_tier")),
        "antigravity-repo policy removed": m(lambda c: c.__setitem__("artifact_registry_repos", [])),
        "AR keep_recent 0": m(lambda c: c["artifact_registry_repos"][0]["cleanup"].__setitem__("keep_recent", 0)),
        "tf AR repo destroyable": m(lambda t: t.replace("prevent_destroy = true", "prevent_destroy = false"), True),
        "vertex API entry removed": m(lambda c: c["absent"].__setitem__("apis", [])),
        "vertex API phase enabled": m(lambda c: c["absent"]["apis"][0].__setitem__("phase", "enabled")),
        "aiplatform.user entry removed": m(lambda c: c["absent"].__setitem__("iam_members", [])),
        "budget phase typo": m(lambda c: c["absent"]["budgets"][0].__setitem__("phase", "keep")),
        "owner removal dropped": m(lambda c: c["absent"].__setitem__("iam_members", [e for e in c["absent"]["iam_members"] if e["role"] != "roles/owner"])),
        "grant owner back": m(lambda c: c["iam_grants"][0]["roles"].append("roles/owner")),
        "grant editor": m(lambda c: c["iam_grants"][0]["roles"].append("roles/editor")),
        "no grants": m(lambda c: c.__setitem__("iam_grants", [])),
        "tf absent iam no depends_on": m(lambda t: t.replace("depends_on = [google_project_iam_member.grants]", ""), True),
        "rdp entry removed": m(lambda c: c["absent"].__setitem__("firewalls", [])),
        "rdp phase typo": m(lambda c: c["absent"]["firewalls"][0].__setitem__("phase", "open")),
        "rdp re-declared open": m(lambda c: c["firewall_rules"].append({"name": "rdp", "protocol": "tcp", "ports": ["3389"], "source": "0.0.0.0/0", "tags": [], "description": "x"})),
        "tf api keeps on destroy": m(lambda t: t.replace("disable_on_destroy         = true", "disable_on_destroy         = false"), True),
        "tf enables aiplatform": m(lambda t: t + '\nresource "google_project_service" "v" { service = "aiplatform.googleapis.com" }\n', True),
        "gemini API entry removed": m(lambda c: c["absent"].__setitem__("apis", [a for a in c["absent"]["apis"] if a["service"] != "generativelanguage.googleapis.com"])),
        "gemini API phase enabled": m(lambda c: [a.__setitem__("phase", "enabled") for a in c["absent"]["apis"] if a["service"] == "generativelanguage.googleapis.com"]),
        "tf enables gemini API": m(lambda t: t + '\nresource "google_project_service" "g" { service = "generativelanguage.googleapis.com" }\n', True),
        "tf min default 1": m(lambda t: t.replace("try(each.value.min_instances, 0)", "try(each.value.min_instances, 1)"), True),
        "tf max default 100": m(lambda t: re.sub(r"try\(each\.value\.max_instances,\s*1\)", "try(each.value.max_instances, 100)", t), True),
        "tf cpu_idle default false": m(lambda t: t.replace("try(each.value.cpu_throttling, true)", "try(each.value.cpu_throttling, false)"), True),
        "tf hardcoded accelerator": m(lambda t: t + '\nresource "x" "y" { accelerator_type = "nvidia-l4" }\n', True),
    }


def main():
    cfg = json.load(open(SRC))
    tf = open(TF).read()
    bad = check(cfg, tf)
    if bad:
        print("FAIL free-tier guard:\n  " + "\n  ".join(bad))
        return 1
    print("PASS free-tier guard: %d Cloud Run services, %d VMs within the declared free tier"
          % (len(cfg.get("cloud_run_services", [])), len(cfg.get("instances", []))))
    weak = []
    for name, (c, t) in mutations(cfg, tf).items():
        got = check(c, t)
        print("  mutation %-32s -> %s" % (name, "RED (%s)" % got[0] if got else "still green"))
        if not got:
            weak.append(name)
    live = open(LIVE).read() if os.path.isfile(LIVE) else ""
    lbad = check_live_modes(live)
    if lbad:
        print("FAIL live guard failure modes:\n  " + "\n  ".join(lbad))
        return 1
    print("PASS live guard: cannot-verify and drift are distinct red modes")
    for name, t in live_mutations(live).items():
        got = check_live_modes(t)
        if t == live:
            got = []  # a mutation that changes nothing is not a proof
        print("  mutation %-32s -> %s" % (name, "RED (%s)" % got[0] if got else "still green"))
        if not got:
            weak.append(name)
    if weak:
        print("FAIL: mutations not caught: %s" % weak)
        return 1
    print("PASS: every mutation turns the guard red")
    return 0


if __name__ == "__main__":
    sys.exit(main())
