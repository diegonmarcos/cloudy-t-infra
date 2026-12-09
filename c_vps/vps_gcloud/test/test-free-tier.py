#!/usr/bin/env python3
"""#2063 free-tier guard for the GCP declarations (c_vps/vps_gcloud/src/terraform.json + main.tf).

The project must stay inside the GCP Always Free tier. CI fails when the declarations allow billable resources:
  - Cloud Run: min_instances > 0, cpu_throttling off (instance-based billing), max_instances missing (unbounded)
    or above free_tier.cloud_run_max_instances_cap, cpu / memory above the declared caps
  - Compute: a machine type outside free_tier.free_machine_types (unless listed in free_tier.exceptions with a
    ticket), a region outside the free regions, a non pd-standard disk or more than 30 GB, any gpu / accelerator
  - Billing: the 1 EUR budget (budget_free_tier) missing or above 1
  - Audit: Vertex AI Data Access logs undeclared
  - main.tf: the Cloud Run defaults must stay min 0 / max bounded / cpu_idle true
Every check is then proven red by its own mutation (a guard that cannot fail is not a guard).
  python3 c_vps/vps_gcloud/test/test-free-tier.py [terraform.json] [main.tf]
"""
import copy, json, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "src", "terraform.json")
TF = sys.argv[2] if len(sys.argv) > 2 else os.path.join(HERE, "..", "src", "main.tf")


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
    if weak:
        print("FAIL: mutations not caught: %s" % weak)
        return 1
    print("PASS: every mutation turns the guard red")
    return 0


if __name__ == "__main__":
    sys.exit(main())
