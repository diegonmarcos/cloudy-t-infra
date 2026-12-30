#!/bin/sh

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_health_agent_budget.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# health-agent: the soft run budget is noted once per slow episode in the journal and alert_resolve, never an alert topic (#2348); the unit's
# TimeoutStartSec is only the hang guard (90 s, one fleet value), and each run records its duration per phase.
# The real report_budget and phase functions are cut from the module and run with a stand-in curl; mutants turn it red.
set -u
ROOT="$(cd "$(dirname "$0")" && pwd)"
while [ ! -d "$ROOT/b_infra/_shared/vm-pilot/src/modules" ] && [ "$ROOT" != "/" ]; do ROOT="$(dirname "$ROOT")"; done
ROOT="$ROOT" python3 - <<'PY'
import json, os, re, subprocess, sys, tempfile
SRC = open(os.environ["ROOT"] + "/b_infra/_shared/vm-pilot/src/modules/agents/health-agent.nix").read()


def func(src, name):
    m = re.search(r"^([ \t]*)" + name + r"\(\) \{(?:[^\n]*\}\n|.*?\n\1\}\n)", src, re.S | re.M)
    assert m, "no function " + name
    return m.group(0).replace("''${", "${")


def run(src):
    """-> list of failures"""
    bad = []
    with tempfile.TemporaryDirectory() as d:
        open(f"{d}/curl", "w").write(f'#!/bin/sh\necho "$*" >> {d}/posts\n')
        os.chmod(f"{d}/curl", 0o755)
        script = (f'VM=vm; BUDGET_SECS=30; SLOW_STAMP={d}/slow; NTFY_URLS="http://n/health_resources"; NTFY_INFO_URLS="http://n/alert_resolve"; PHASES=\'"docker":1\'\n'
                  + func(src, "report_budget")
                  + 'n() { grep -c . ' + d + '/posts 2>/dev/null || echo 0; }\n'
                  + 'for ms in 30000 31000 45000 2000 31000; do report_budget $ms; echo "$ms $(n)"; done\n')
        r = subprocess.run(["bash", "-euc", script], env=dict(os.environ, PATH=f"{d}:{os.environ['PATH']}"), capture_output=True, text=True)
        got = [l.split()[-1] for l in r.stdout.split("\n") if l]
        if got != ["0", "1", "1", "1", "2"]:
            bad.append(f"posts after runs of 30, 31, 45, 2, 31 s: {got} {r.stderr}")
        posts = open(f"{d}/posts").read() if os.path.exists(f"{d}/posts") else ""
        if "http://n/alert_resolve" not in posts or "http://n/health_resources" in posts or "Priority: 2" not in posts or "over the 30s budget" not in posts:
            bad.append("the slow-run note is not the declared report: " + posts[:200])
        if "health-agent slow:" not in r.stderr:
            bad.append("the slow run is not written to the journal")
    # the phase marks are JSON with the host's real date AND with a date that has no %N (busybox-style: it prints
    # the format letters literally, as oci-apps did on 2026-12-25)
    with tempfile.TemporaryDirectory() as d:
        open(f"{d}/date", "w").write('#!/bin/sh\ncase "$1" in +%s) echo 1798174628 ;; *) echo "1798174628${1#+%s}" ;; esac\n')
        os.chmod(f"{d}/date", 0o755)
        for label, path in (("real date", os.environ["PATH"]), ("date without %N", f"{d}:{os.environ['PATH']}")):
            r = subprocess.run(["bash", "-euc", func(src, "now_ms") + 'T0=$(now_ms); T_LAST=$T0; PHASES=""\n' + func(src, "phase")
                                + 'phase a; phase b; D=$(($(now_ms) - T0)); echo "{$PHASES} $D"'],
                               env=dict(os.environ, PATH=path), capture_output=True, text=True)
            try:
                js, dur = r.stdout.rsplit(" ", 1)
                assert list(json.loads(js)) == ["a", "b"] and int(dur) >= 0 and not r.stderr
            except Exception:
                bad.append(f"phase marks / duration broken with {label}: {r.stdout!r} {r.stderr[:200]!r}")
    return bad


def pressure(src):
    """#2486 -> posts after (cpu, sheds) = ok, over, over again, ok, shed"""
    with tempfile.TemporaryDirectory() as d:
        open(f"{d}/curl", "w").write(f'#!/bin/sh\necho "$*" >> {d}/posts\n')
        os.chmod(f"{d}/curl", 0o755)
        script = (f'VM=vm; CPU_PSI_MAX=40; PRESSURE_STAMP={d}/p; NTFY_URLS="http://n/health_resources"\n' + func(src, "report_pressure")
                  + f'for a in "40 0" "41 0" "90 0" "10 0" "10 1"; do report_pressure $a; grep -c . {d}/posts 2>/dev/null || echo 0; done\n'
                  + f'CPU_PSI_MAX=0; rm -f {d}/p; report_pressure 99 9; grep -c . {d}/posts\n')
        r = subprocess.run(["bash", "-uc", script], env=dict(os.environ, PATH=f"{d}:{os.environ['PATH']}"), capture_output=True, text=True)
        return r.stdout.split()


fails = run(SRC)
if pressure(SRC) != ["0", "1", "1", "1", "2", "2"]:
    fails.append(f"#2486 pressure posts: {pressure(SRC)}")
if pressure(SRC.replace('[ "$2" -eq 0 ]', 'true')) == ["0", "1", "1", "1", "2", "2"]:
    fails.append("#2486 mutant that ignores shedder stops survived")
if re.findall(r"^ +TimeoutStartSec=(\d+)$", SRC, re.M) != ["90"]:
    fails.append("TimeoutStartSec is not the single 90 s hang guard")
if "healthBudgetSecs = protDefaults.health_agent_budget_secs or 30;" not in SRC:
    fails.append("the budget is not one fleet value of 30 s")
for field in ('"duration_ms": $DURATION_MS', '"phases_ms": {$PHASES}', 'report_budget "$DURATION_MS"'):
    if field not in SRC:
        fails.append("missing " + field)
if "%3N" in SRC:
    fails.append("date +%s%3N is not portable (oci-apps has no %N); use now_ms")
for name, old, new in (("now_ms trusts a non-numeric %N", '""|*[!0-9]*)', 'NEVERMATCH)'),
                       ("back to the alert topic", "for _ntfy in $NTFY_INFO_URLS; do", "for _ntfy in $NTFY_URLS; do"),
                       ("never warns", "[ \"$1\" -le $((BUDGET_SECS * 1000)) ]", "true"), ("warns every run", '[ -f "$SLOW_STAMP" ] && return 0', ":")):
    mutant = SRC.replace(old, new)
    assert mutant != SRC, name
    if not run(mutant):
        fails.append("mutant not caught: " + name)
for f in fails:
    print("  FAIL " + f)
print("FAIL" if fails else "PASS")
sys.exit(1 if fails else 0)
PY
