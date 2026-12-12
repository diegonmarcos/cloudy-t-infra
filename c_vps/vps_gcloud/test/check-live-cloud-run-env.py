#!/usr/bin/env python3
"""#2066 live guard (read-only): fail if any live Cloud Run service carries a secret-looking env NAME with a literal value
instead of a Secret Manager reference. Never prints values, only service and env names.
  python3 check-live-cloud-run-env.py [project]        needs gcloud with run.services.list (viewer) in CI
  python3 check-live-cloud-run-env.py --file svc.json  offline, input is `gcloud run services list --format=json`
"""
import json, re, subprocess, sys

SECRETISH = re.compile(r"(SECRET|TOKEN|PASSWORD|PASSWD|KEY|COOKIE|CREDENTIAL|PRIVATE)", re.I)


def offenders(services):
    bad = []
    for s in services:
        name = s.get("metadata", {}).get("name", "?")
        for c in s.get("spec", {}).get("template", {}).get("spec", {}).get("containers", []):
            for e in c.get("env", []):
                if SECRETISH.search(e.get("name", "")) and "valueFrom" not in e and e.get("value", "") != "":
                    bad.append("%s: env %s is a literal value, use a Secret Manager reference" % (name, e["name"]))
    return bad


def selftest():
    lit = [{"metadata": {"name": "x"}, "spec": {"template": {"spec": {"containers": [{"env": [{"name": "COOKIE_SECRET", "value": "v"}]}]}}}}]
    ref = [{"metadata": {"name": "x"}, "spec": {"template": {"spec": {"containers": [{"env": [{"name": "COOKIE_SECRET", "valueFrom": {"secretKeyRef": {}}}]}]}}}}]
    return bool(offenders(lit)) and not offenders(ref)


def main():
    if not selftest():
        print("selftest failed"); return 2
    if len(sys.argv) > 2 and sys.argv[1] == "--file":
        data = json.load(open(sys.argv[2]))
    else:
        proj = sys.argv[1] if len(sys.argv) > 1 else "diegonmarcos-infra-prod"
        data = json.loads(subprocess.check_output(["gcloud", "run", "services", "list", "--project", proj, "--format=json"]))
    bad = offenders(data)
    for b in bad:
        print("FAIL", b)
    print("live cloud run env: %d services, %d plaintext secret-like envs" % (len(data), len(bad)))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
