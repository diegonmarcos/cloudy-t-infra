#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_tls_cert_sans.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2258: oci-mail's one TLS cert (acme.sh, DNS-01) must carry maddy's mesh name beside *.diegonmarcos.com, and the renew
# script must reissue when the cert on disk lacks a declared SAN (before, it only issued when there was no cert at all).
# Runs the renew script taken from tls-acme.nix against a real openssl cert and a stubbed acme.sh. Two mutants go red.
set -eu
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
python3 - "$ROOT" <<'PY'
import json, os, re, subprocess, sys, tempfile
root = sys.argv[1]
src = open(f"{root}/b_infra/nixhm-sudo-oci-mail/src/tls-acme.nix").read()
mesh = json.load(open(f"{root}/1_cloud-configs/dist/_cloud-data-consolidated.json"))["services"]["maddy"]["dns"]
def fail(m): sys.exit(f"FAIL: {m}")
if not mesh.endswith(".mesh.diegonmarcos.com"): fail(f"maddy's declared dns is not a mesh name: {mesh}")
if "certDomains = [ domain consolidated.services.maddy.dns ];" not in src: fail("cert SANs are not derived from maddy's declared dns")
body = re.search(r"text = ''\n(.*?)\n    '';\n  };", src, re.S).group(1)
WANT = ["*.diegonmarcos.com", mesh]

def run(sans, issue_rc=0, mutate=lambda s: s):
    """Run the renew script with a cert holding `sans` (None = no cert); return (rc, acme.sh calls)."""
    with tempfile.TemporaryDirectory() as w:
        os.makedirs(f"{w}/tls"); os.makedirs(f"{w}/.acme.sh"); os.makedirs(f"{w}/bin")
        os.makedirs(f"{w}/.config/home-manager/.secrets.d")
        open(f"{w}/.config/home-manager/.secrets.d/CF_API_TOKEN", "w").write("x")
        for path, text in ((f"{w}/.acme.sh/acme.sh", f'echo "$*" >> {w}/calls\ncase "$*" in *--issue*) exit {issue_rc};; esac\n'),
                           (f"{w}/bin/docker", "exit 0\n")):
            open(path, "w").write("#!/bin/sh\n" + text); os.chmod(path, 0o755)
        if sans:
            subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes",
                            "-days", "1", "-subj", "/CN=t", "-addext", "subjectAltName=" + ",".join("DNS:" + s for s in sans),
                            "-keyout", f"{w}/tls/privkey.pem", "-out", f"{w}/tls/fullchain.pem"], check=True, capture_output=True)
        s = mutate(body)
        for a, b in (("${lib.concatStringsSep \" \" certDomains}", " ".join(WANT)), ("${tlsDir}", f"{w}/tls"),
                     ("${domain}", "*.diegonmarcos.com"), ("${acmeEmail}", "t@example.invalid"),
                     ("HOME=/home/ubuntu", f"HOME={w}"), ('export PATH="', f'export PATH="{w}/bin:')):
            s = s.replace(a, b)
        r = subprocess.run(["sh", "-c", s], capture_output=True, text=True, cwd=w)
        calls = open(f"{w}/calls").read().splitlines() if os.path.exists(f"{w}/calls") else []
        return r.returncode, calls

issued = lambda calls: [c for c in calls if "--issue" in c]
def check(mutate=lambda s: s):
    for name, sans in (("cert without the mesh SAN", WANT[:1]), ("no cert", None)):
        rc, calls = run(sans, mutate=mutate)
        got = issued(calls)
        if rc or len(got) != 1 or any(f"-d {d}" not in got[0] for d in WANT): return f"{name}: rc={rc} issue={got}"
    rc, calls = run(WANT, mutate=mutate)
    if rc or issued(calls) or not any("--install-cert" in c for c in calls): return f"complete cert: rc={rc} {calls}"
    rc, calls = run(WANT[:1], issue_rc=1, mutate=mutate)
    if rc or not any("--renew-all" in c for c in calls): return f"failed issue must keep renewing the old cert: rc={rc} {calls}"
    return None

err = check()
if err: fail(err)
for name, m in (("only issues without a cert", lambda s: s.replace('[ -n "$MISSING" ]', '[ ! -f "$TLS_DIR/fullchain.pem" ]')),
                ("mesh name not requested", lambda s: s.replace('ARGS="$ARGS -d $d"', 'ARGS="-d \'*.diegonmarcos.com\'"'))):
    if m(body) == body: fail(f"mutant did not apply: {name}")
    if check(m) is None: fail(f"mutant survived: {name}")
print(f"ok   cert SANs {WANT}: reissued when missing, left alone when complete, old cert kept on a failed issue; 2 mutants red")
PY
