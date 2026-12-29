#!/bin/sh

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_errors_only_publishers.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# Errors only: the host publishers post a recovery or a success to alert_resolve (tagged from-<alert topic>, so Cloud Chat still
# resolves the error post), never to the alert topic; an error stays. Each real function is extracted from its module and run
# with a stand-in curl; each is run again against a planted mutation and must turn red. Also: every alert_resolve post carries a
# from-<topic> tag, no success or info post reaches an alert topic, and no notify-policy channel lists alert_resolve.
set -u
ROOT="$(cd "$(dirname "$0")" && pwd)"
while [ ! -d "$ROOT/b_infra/_shared/vm-pilot/src/modules" ] && [ "$ROOT" != "/" ]; do ROOT="$(dirname "$ROOT")"; done
ROOT="$ROOT" python3 - <<'PY'
import json, os, re, subprocess, sys, tempfile
ROOT = os.environ["ROOT"]
M = f"{ROOT}/b_infra/_shared/vm-pilot/src/modules"
SRC = {n: open(p).read() for n, p in {"shed": f"{M}/protection/load-shedder.nix", "tier1": f"{M}/protection/tier1-apps.nix",
       "journal": f"{M}/scripts/journal-ntfy.sh", "mail": f"{ROOT}/1_cicd/src/ops/cloud-health-mail-full.sh"}.items()}

def func(src, name):
    m = re.search(r"^([ \t]*)" + name + r"\(\) \{.*?\n\1\}\n", src, re.S | re.M)
    assert m, "no function " + name
    return m.group(0).replace("''${", "\0").replace("${ntfyBase}", "http://edge").replace("\0", "${")

def posts(script):
    with tempfile.TemporaryDirectory() as d:
        open(f"{d}/curl", "w").write('#!/bin/sh\nt=; u=\nwhile [ $# -gt 0 ]; do case "$1" in -H) case "$2" in "Tags: "*) t=${2#Tags: };; esac; shift;; '
                                     '--max-time|-d|-X) shift;; http*) u=$1;; esac; shift; done\n' f'echo "${{u##*/}}|$t" >> {d}/posts\n')
        os.chmod(f"{d}/curl", 0o755)
        r = subprocess.run(["bash", "-c", script], env=dict(os.environ, PATH=f"{d}:{os.environ['PATH']}"), capture_output=True, text=True)
        assert r.returncode == 0, r.stderr
        return open(f"{d}/posts").read().split() if os.path.exists(f"{d}/posts") else []

PRE = "VM=vm; NTFY_TOPIC=health_resources; NTFY_INFO_TOPIC=alert_resolve; NTFY_BASE=http://edge; NTFY_WG_BASE=http://wg; logger() { :; }\n"
def shed(src):
    got = posts(PRE + func(src, "ntfy_send") + 'ntfy_send 3 warn W b; ntfy_send 2 info R b')
    return got == ["health_resources|shedder,vm", "alert_resolve|white_check_mark,from-health_resources,shedder,vm"]
def tier1(src):
    got = posts(PRE + func(src, "ntfy") + 'ntfy 5 "CIRCUIT OPEN" b s; ntfy 2 "Tier-1 resolved: s" b s')
    return got == ["health_resources|tier1,vm,s", "alert_resolve|white_check_mark,from-health_resources,tier1,vm,s"]
def journal(src):
    res = re.search(r'^[ \t]*ntfy_post 2 .*resolved.*?\|\| continue$', src, re.M)
    assert res
    line = res.group(0).replace("|| continue", "")
    got = posts(PRE + func(src, "ntfy_post") + '_t=logs_journal; _u=x; _st=active; _load=loaded; _res=success; _since=0\nntfy_post 3 logs_journal T b\n' + line)
    return got == ["logs_journal|journal,vm", "alert_resolve|journal,vm,white_check_mark,from-logs_journal"]
def mail(src):
    m = re.search(r'^[ \t]*TOPIC="\$NTFY_TOPIC"\n[ \t]*if .*; fi$', src, re.M)
    if not m or "$NTFY_URL/$TOPIC'" not in src: return False
    out = lambda prio: subprocess.run(["sh", "-c", f"NTFY_TOPIC=health_report_cloud-mail-health-full; PRIORITY={prio}; TAGS=x\n{m.group(0)}\necho $TOPIC $TAGS"],
                                      capture_output=True, text=True).stdout.split()
    return out(2) == ["alert_resolve", "x,from-health_report_cloud-mail-health-full"] and out(3) == ["health_report_cloud-mail-health-full", "x"]

fails = 0
for name, fn, mut in (("shed", shed, ('[ "$_sev" = info ]', "false")), ("tier1", tier1, ('[ "$_prio" -le 2 ]', "false")),
                      ("journal", journal, ('ntfy_post 2 "${INFO_TOPIC:-alert_resolve}"', 'ntfy_post 2 "$_t"')), ("mail", mail, ('[ "$PRIORITY" -le 2 ]', "false"))):
    ok = fn(SRC[name])
    broken = SRC[name].replace(*mut)
    assert broken != SRC[name], name + ": mutant did not apply"
    red = not fn(broken)
    print(("  ok   " if ok and red else "  FAIL ") + name + ": success to alert_resolve, error to the alert topic" + ("" if red else " (mutant not caught)"))
    fails += not (ok and red)
def clean(got):
    """got: "topic|tags" lines of success/info (priority <= 2) posts"""
    return all(t.split("|")[0] == "alert_resolve" and re.search(r"(^|,)from-[a-z]", t.split("|")[1]) for t in got)

def low(src):   # journal low-priority events (lint, hourly cap)
    return clean(posts(PRE + func(src, "ntfy_post") + 'ntfy_post 2 alert_resolve T b'))

def channels(pol):
    found = []
    def walk(o, key=""):
        if isinstance(o, dict):
            for k, v in o.items():
                if k == "alert_resolve": found.append(key)
                walk(v, k)
        elif isinstance(o, list):
            for v in o: walk(v, key)
        elif o == "alert_resolve" and key != "info_topic": found.append(key)
    walk(pol)
    return not found

POL = json.load(open(f"{ROOT}/1_cloud-configs/src/inputs/notify-policy.json"))
for name, ok, red in (
        ("journal low-priority post is from- tagged", low(SRC["journal"]), not low(SRC["journal"].replace(',from-logs_journal"', '"'))),
        ("an untagged alert_resolve post fails", True, not clean(["alert_resolve|journal,vm"])),
        ("a success or info post on an alert topic fails", True, not clean(["health_resources|from-health_resources"])),
        ("no channel lists alert_resolve", channels(POL), not channels({**POL, "x": {"legacy_topics": ["alert_resolve"]}})
                                                        and not channels({**POL, "x": {"topic_channels": {"alert_resolve": "c"}}}))):
    print(("  ok   " if ok and red else "  FAIL ") + name + ("" if red else " (mutant not caught)"))
    fails += not (ok and red)
print("FAIL" if fails else "PASS")
sys.exit(1 if fails else 0)
PY
