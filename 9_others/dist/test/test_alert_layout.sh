#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_alert_layout.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# Test (#2184): the declared alert layout (notify-policy.json#alert_layout).
#  parity   : every message type seen in the 2026-12-18 P1 inventory classifies
#             to a declared event type with a declared channel; every channel
#             that existed keeps a destination (merge, never delete); only the
#             c3-obsv-alerts-critical stream (the paging stream) goes to Telegram
#  per rule : a real error pages, a noise case does not, a retired peer is
#             suppressed, an unknown message is routed to c3-stores-4-run-dagu 'unrouted'
#  #2215    : route parity of the channel-tree renames against the frozen layout
#             (1_cloud-configs/src/test/fixtures/alert-layout-before-2215.json) through
#             chat-rename-2215.json: total, events, topics, flags, errors-only, tree
#             coverage (chat_tree), and mutations that must turn the parity red
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
exec python3 -I - "$ROOT/1_cloud-configs/src/inputs/notify-policy.json" "$ROOT/1_cloud-configs/dist/_cloud-data-consolidated.json" "$ROOT/1_cloud-configs/src/test/fixtures/alert-layout-before-2215.json" "$ROOT/1_cloud-configs/src/inputs/chat-rename-2215.json" <<'PY'
import json, os, re, sys
L = json.load(open(sys.argv[1]))["alert_layout"]
ET, CH = L["event_types"], L["channels"]
rules = [(re.compile(r["match"]), r["event"]) for r in L["classifiers"]["rules"]]
fails = []
def check(name, cond):
    print(("  ok   " if cond else "  FAIL ") + name)
    if not cond: fails.append(name)

def classify(text):
    for rx, ev in rules:
        if rx.search(text): return ev
    return "unrouted"

# Legacy channels that existed on 2026-12-18 (mattermost.channels_grouped).
LEGACY = """ci_dagu ci_gha ci_repos-commits deploy_containers deploy_dagu deploy_ship dev_commits dev_pull-requests
dev_releases fleet_advisory health_containers health_dns health_endpoints health_mesh
health_report_cloud-health-full-2 health_report_cloud-health-full-daily health_report_cloud-mail-health-full
health_report_cloud-sec-data-report health_report_cloud-sec-network-report health_resources health_targets
infra_mail-health logs_journal ops_backups ops_reports sec_audit sec_connections sec_tls sec_yara""".split()
mapped = {}
for name, c in CH.items():
    for t in c["legacy_topics"]:
        check(f"legacy channel {t} maps to one new channel", mapped.setdefault(t, name) == name)
# every ntfy topic the fleet declares (configs.ntfy.topics) keeps a destination too
decl = [t["name"] for t in json.load(open(sys.argv[2]))["configs"]["ntfy"]["topics"]]
check("declared ntfy topics found (" + str(len(decl)) + ")", len(decl) >= 28)
check("every declared ntfy topic keeps a destination: " + ",".join(t for t in decl if t not in mapped), all(t in mapped for t in decl))
# every infra channel of the c3 alert catalogue (the list Cloud C3 > Alerts and Cloud Chat read) keeps a destination: a new infra
# channel without a layout entry turns this red (cloud-sa-notifications was such a gap)
cat_p = os.path.join(os.path.dirname(sys.argv[1]), "../../../a_solutions/infra-api_cloudy-c3-api/src/code/api/alert-channels.json")
if os.path.exists(cat_p):
    infra = [c.get("topic") or c["id"].split(":", 1)[1] for c in json.load(open(cat_p))["channels"] if c["section"] == "infra"]
    check("every infra channel of alert-channels.json (%d) has a layout destination: %s" % (len(infra), ",".join(t for t in infra if t not in mapped)), len(infra) >= 30 and all(t in mapped for t in infra))
else:
    print("  skip a_solutions not checked out: infra catalogue parity not checked")
chat_p = os.path.join(os.path.dirname(sys.argv[1]), "../../../a_solutions/user-comm_chat-mattermost/build.json")
if os.path.exists(chat_p):
    RT = json.load(open(chat_p))["alert_routing"]["topic_channels"]
    want_t = {t: (n.replace("c3-svc-app-<name>", "c3-svc-app-cloud-superapp")) for n, c in CH.items() for t in c["legacy_topics"] if t != "all"}
    check("Cloud Chat alert_routing.topic_channels equals the alert_layout topic mapping (names and topics)", RT == want_t)
else:
    print("  skip a_solutions not checked out: Cloud Chat routing parity not checked")
# #2348 the report rules: one declaration, and every consumer in cloudy-u-containers agrees with it
RR = L["report_routing"]
check("report_routing: the control topic is listed by no channel (a report is never a post)", not [n for n, c in CH.items() if RR["info_topic"] == n or RR["info_topic"] in c.get("legacy_topics", [])])
dags = os.path.join(os.path.dirname(sys.argv[1]), "../../../a_solutions/infra-obs_dagu/src/dags")
if os.path.isdir(dags):
    src = lambda n: open(os.path.join(dags, n)).read()
    env = dict(re.findall(r'^  - (PROOF_[A-Z]+): "([^"]*)"', src("dev_gha-status.yaml"), re.M))
    want = {"PROOF_DISPATCH": " ".join(RR["proof_workflows"]["dispatch_only"]), "PROOF_ALWAYS": " ".join(RR["proof_workflows"]["always"])}
    check("dev_gha-status declares exactly the proof workflows of report_routing", env == want)
    check("mutant caught: a proof list that drifted", env != dict(want, PROOF_ALWAYS=""))
    check("no retired DAG has a definition", not [d for d in RR["retired_dags"] if os.path.exists(os.path.join(dags, d + ".yaml"))])
    for f in ("ops_git-sync.yaml", "ops_docker-prune.yaml", "ops_deploy-digest.yaml"):
        check(f + " publishes its report to " + RR["info_topic"], "$NTFY_URL/" + RR["info_topic"] in src(f))
else:
    print("  skip a_solutions not checked out: report routing parity not checked")
check("every legacy channel keeps a destination: " + ",".join(t for t in LEGACY if t not in mapped), all(t in mapped for t in LEGACY))
check("every event type names a declared channel", all(e["channel"] in CH or e["channel"] == "c3-svc-app-<name>" for e in ET.values()))
check("every channel event is a declared event type", all(ev in ET for c in CH.values() for ev in c["events"]))
check("every event type is listed by its channel", all(n in CH[e["channel"]]["events"] for n, e in ET.items() if e["channel"] in CH))
check("per-app and per-site channels cover the app and site event types", set(L["per_app_channels"]["event_types"]) <= set(ET))
check("every classifier targets a declared event type", all(ev in ET for _, ev in rules))
check("unrouted sink is a declared channel and event", L["unrouted_channel"] in CH and "unrouted" in ET)
check("telegram only for the paging stream c3-obsv-alerts-critical", L["telegram_channels"] == ["c3-obsv-alerts-critical"])
check("paging events land on c3-obsv-alerts-critical or are the disk-over-90 exception",
      all(e["channel"] == "c3-obsv-alerts-critical" or n == "host.disk_over_90" for n, e in ET.items() if e["page"]))
check("every page event re-pages no sooner than 6 h", all(e.get("repage_secs", 21600) >= 21600 for e in ET.values() if e["page"]))

# P1 inventory: (sample text from the channels, expected event type)
P1 = [
 ("[web-server] Tier-1 CIRCUIT OPEN: stalwart-sorter", "tier1.circuit_open"),
 ("[web-server] Tier-1 restart: stalwart Attempt 1/3", "tier1.restart_attempt"),
 ("[arm-server-1] disk-watchdog (err) Failed to start disk-watchdog.service", "disk_watchdog.failed"),
 ("[arm-server-1] disk-watchdog resolved disk-watchdog.service is inactive; failure first seen", "journal.unit_resolved"),
 ("[arm-server-1] rescue-ssh resolved rescue-ssh.service is active; failure first seen", "journal.unit_resolved"),
 ("[arm-server-1] unknown (warning) systemd: rescue-ssh.service: Failed with result 'exit-code'", "journal.unit_failed"),
 ("[services-server] unknown (warning) kernel: nf_conntrack: table full, dropping packet", "journal.kernel_warning"),
 ("[services-server] unknown (warning) nat64-tayga.service:28: Ignoring unknown escape sequences", "journal.unit_failed"),
 ("[services-server] Memory pressure WARN memPSI=37", "host.memory_pressure"),
 ("Health: 7 down, 150 up Probe report", "probe.report"),
 ("Service Endpoint DOWN DOWN endpoints: null (https://ide.diegonmarcos.com/)", "endpoint.down"),
 ("Mesh Health FAILED Unreachable peers: gcp-t4", "mesh.peer_unreachable"),
 ("Mail reconciliation could not read Stalwart", "mail.reconcile_unreadable"),
 ("Mail auto-repair FAILED - 0 of 2 re-injected", "mail.autorepair_failed"),
 ("Mail auto-repaired - 1 recovered, 2 deferred", "mail.autorepair_ok"),
 ("Mail Health OK (67/79 passed)", "mail.health_ok"),
 ("[oci-apps] Vault DB backup FAILED borg create failed", "backup.vault_failed"),
 ("Daily DB Backup OK (13 dumps)", "backup.daily_ok"),
 ("Daily Ops Summary", "report.daily_ops_summary"),
 ("Weekly Capacity Review", "report.weekly_capacity"),
 ("Sauron Scanner(s) Down 1/4 running", "sec.yara_scanner_down"),
 ("Auth log analysis, last 24 h", "sec.auth_log_analysis"),
 ("Daily Connection Report (Dec 18)", "sec.connection_report"),
 ("Evidence Vault - 2026-12-18", "sec.evidence_vault"),
 ("[Dagu FAIL] dev_gha-status DAG: dev_gha-status Status: failed", "dagu.failed"),
 ("[tier1] Tier-1 resolved: stalwart is running again", "tier1.resolved"),
 ("[web-server] Tier-1 config: stalwart not deployed here", "tier1.config_absent"),
 ("[oci-apps] home-manager switch FAILED: activation script exited 1", "host.nix_switch_failed"),
 ("[oci-mail] Container drift: 3 outdated containers (caddy, db, maddy)", "host.container_drift"),
 ("[oci-apps] Deploy FAILED: compose up refused the stack", "host.deploy_failed"),
]
for text, want in P1:
    got = classify(text)
    check(f"P1 '{text[:48]}' -> {want}", got == want and ET[got]["channel"] in CH)

# Per-rule: a real error still pages; noise does not.
def pages(ev): return ET[ev]["page"]
check("real error: tier-1 circuit open pages", pages("tier1.circuit_open"))
check("real error: stalwart down pages", pages("mail.stalwart_down"))
check("real error: disk over 90 pages", pages("host.disk_over_90"))
check("real error: 2nd consecutive vault backup failure pages", pages("backup.vault_failed_twice") and not pages("backup.vault_failed"))
check("real error: reconcile unreadable pages only after more than 2 runs", pages("mail.reconcile_unreadable_over_2_runs") and not pages("mail.reconcile_unreadable") and ET["mail.reconcile_unreadable"]["escalate_after_runs"] == 2)
check("real error: majority of mesh peers down pages", pages("mesh.majority_down"))
check("noise: restart attempts do not page", not pages("tier1.restart_attempt"))
check("noise: journal repeats do not page and carry a count", not pages("journal.unit_failed") and ET["journal.unit_failed"]["count"] and ET["journal.unit_failed"]["repeat_secs"] == 3600)
check("noise: one mesh peer down does not page", not pages("mesh.peer_unreachable") and ET["mesh.peer_unreachable"]["on_change_only"])
check("noise: probe report is change-only", not pages("probe.report") and ET["probe.report"]["on_change_only"])
check("noise: dagu failure is one per streak, no page", not pages("dagu.failed") and ET["dagu.failed"]["one_per_streak"])
check("noise: stalwart-sorter down does not page", not pages("mail.sorter_down"))
check("deploy grace: 10 minutes, 3 failed restarts, 4 checks", L["deploy_grace"]["secs"] == 600 and L["deploy_grace"]["circuit_open_needs_failed_restarts"] == 3 and L["deploy_grace"]["checks_before_first_attempt"] == 4)
check("retired peer gcp-t4 is declared and suppressed from probes and mesh", any(r["id"] == "gcp-t4" and set(r["suppress"]) >= {"probes", "mesh"} for r in L["retired"]) and ET["mesh.peer_unreachable"]["retired_suppressed"])
check("gcp-proxy is HELD (unknown, never down, no page, reversible), not retired", any(h["id"] == "gcp-proxy" and h["probe_state"] == "unknown" and h["page"] is False and h["reversible"] and set(h["suppress"]) >= {"probes", "mesh", "disk_guard"} for h in L["held"]) and all(r["id"] != "gcp-proxy" for r in L["retired"]))
eo = L["errors_only"]
check("errors only: every recovery and every all-clean event type is declared and exists", all(e in ET for e in eo["resolve_in_place"] + eo["drop_when_clean"]) and not set(eo["resolve_in_place"]) & set(eo["drop_when_clean"]))
check("errors only: none of them can page", all(not ET[e]["page"] for e in eo["resolve_in_place"] + eo["drop_when_clean"]))
check("errors only: the digest posts only when something is open", L["digest"].get("only_when_open") is True)
check("hosts: one c3-infra-host-<peer> channel per declared peer, category C3 Infra, event types exist", L["hosts"]["category"] == "C3 Infra" and L["hosts"]["channel"] == "c3-infra-host-<peer>" and all(e in ET for e in L["hosts"]["event_types"]) and set(L["hosts"]["split_topics"]) <= set(mapped))
# #2211 P4a/P4b: a host channel carries ONLY host-level issues, its display name follows 'C3 Infra: <peer>'
HL = L["hosts"]["host_level"]
def rx(p): return re.compile(p[4:], re.I) if p.startswith("(?i)") else re.compile(p)
def host_level(topic, title, body=""):
    return topic in HL["always_topics"] or any(rx(p).search(title + "\n" + body) for p in HL["match"])
check("hosts: display name is 'C3-Infra: Host-<peer>'", L["hosts"]["display"] == "C3-Infra: Host-{peer}")
check("host-level: a nix / home-manager switch failure lands in the host channel", host_level("health_resources", "[oci-apps] home-manager switch FAILED", "activation script exited 1"))
check("host-level: a container deployment error lands in the host channel", host_level("health_resources", "[oci-apps] Deploy FAILED", "compose up refused the stack"))
check("host-level: an outdated / missing container (drift) item lands in the host channel", host_level("health_containers", "[oci-mail] Container drift", "3 outdated containers: caddy, db, maddy") and host_level("health_containers", "[oci-mail] missing container maddy", ""))
check("host-level: OS issues (disk, memory, kernel, systemd, journal) and tier1 land in the host channel", all(host_level(t, ti, b) for t, ti, b in [("health_resources", "[oci-apps] Disk 94%", ""), ("health_resources", "[oci-apps] Memory pressure", ""), ("logs_journal", "[arm-server-1] unit failed", ""), ("health_resources", "[web-server] Tier-1 CIRCUIT OPEN: stalwart", ""), ("health_resources", "[oci-apps] kernel: oom-killer", "")]))
check("host-level: a service error NEVER lands in a host channel (container unhealthy, endpoint down, app crash, http 5xx)", not any(host_level("health_containers" if i % 2 else "health_resources", ti, b) for i, (ti, b) in enumerate([("[oci-apps] Container webmail unhealthy", "healthcheck failing"), ("[oci-apps] Service Endpoint DOWN", "https://ide.diegonmarcos.com/ HTTP 502"), ("[oci-mail] stalwart crash loop", "panic in handler"), ("[oci-apps] mattermost-bots restarting", "exit 1")])))
check("host-level: the service-error destination is the consolidated stream", HL["service_errors_route_to"] == "c3-obsv-alerts-critical" and HL["service_errors_route_to"] in CH)
check("host-level: the nix switch, deploy and drift events are declared host events on the host channel and none pages", {"host.nix_switch_failed", "host.deploy_failed", "host.container_drift"} <= set(L["hosts"]["event_types"]) and all(ET[e]["channel"] == "c3-infra-host-<peer>" and not ET[e]["page"] for e in ("host.nix_switch_failed", "host.deploy_failed", "host.container_drift")))
chat_p2 = os.path.join(os.path.dirname(sys.argv[1]), "../../../a_solutions/user-comm_chat-mattermost/build.json")
if os.path.exists(chat_p2):
    CH_H = json.load(open(chat_p2))["alert_routing"]["hosts"]
    check("host-level: Cloud Chat routes with exactly the declared host_level and display", CH_H.get("host_level") == {k: HL[k] for k in ("always_topics", "match")} and CH_H.get("display") == L["hosts"]["display"])
else:
    print("  skip a_solutions not checked out: Cloud Chat host-level parity not checked")
check("unknown message is routed to c3-stores-4-run-dagu as unrouted", classify("something nobody declared") == "unrouted" and ET["unrouted"]["channel"] == "c3-stores-4-run-dagu" and ET["unrouted"]["tag"] == "unrouted")

# ── #2215 route parity of the channel-tree renames (plan 4___ASSETS___/2215/plan.md section 6) ─────────────────────────────────────────
FROZEN = json.load(open(sys.argv[3]))["alert_layout"]
# declared after the freeze: info_digest, the topic successes and recoveries are published to (alert topics carry errors only);
# parity still covers every other field
FROZEN["channels"]["c3_obsv_engines_ops-reports"]["legacy_topics"].append("info_digest")
MAP = json.load(open(sys.argv[4]))
TREE = json.load(open(sys.argv[1]))["chat_tree"]

def rename_of(m, old):
    """The new slug of a frozen channel name (or template), None when the mapping has no row for it."""
    for k in ("channels", "templates"):
        if old in m.get(k, {}):
            return m[k][old]
    return old if old in m.get("unchanged", []) else None

def parity(F, Lnew, m):
    """Every failure of plan section 6 points 1-5 for a frozen layout F, a live layout Lnew and a mapping m (empty list = parity)."""
    errs = []
    old_ch = list(F["channels"]) + sorted({e["channel"] for e in F["event_types"].values()} - set(F["channels"]))
    new_of = {o: rename_of(m, o) for o in old_ch}
    # 1 total and one-to-one
    errs += [f"1 no new slug for {o}" for o, n in new_of.items() if n is None]
    seen = {}
    for o, n in new_of.items():
        if n is not None and seen.setdefault(n, o) != o:
            errs.append(f"1 {o} and {seen[n]} share the slug {n}")
    errs += [f"1 {o} -> {n} is not a channel of the live layout" for o, n in new_of.items() if n is not None and n not in Lnew["channels"] and n != "c3-svc-app-<name>"]
    errs += [f"1 live channel {n} has no frozen origin" for n in Lnew["channels"] if n not in new_of.values() and n not in m.get("created", {})]
    # #2243 a created channel is new: declared in the layout as created, with no former name, never also a rename target
    errs += [f"1 created channel {n} is not declared as created in the live layout" for n in m.get("created", {}) if (Lnew["channels"].get(n) or {}).get("created") != m["created"][n] or (Lnew["channels"].get(n) or {}).get("legacy_names")]
    errs += [f"1 created channel {n} is also a rename target" for n in m.get("created", {}) if n in new_of.values()]
    # 2 events (and 4: every other field byte-identical: page, dedup_key, repage_secs, grace, resolved_event, escalation ...)
    moved = m.get("events_moved", {})
    for ev, e in F["event_types"].items():
        cur = Lnew["event_types"].get(ev)
        if cur is None:
            errs.append(f"2 event {ev} lost"); continue
        want = moved.get(ev) or new_of.get(e["channel"])
        if cur["channel"] != want:
            errs.append(f"2 event {ev}: {cur['channel']} != rename({e['channel']}) = {want}")
        if {k: v for k, v in cur.items() if k != "channel"} != {k: v for k, v in e.items() if k != "channel"}:
            errs.append(f"4 event {ev}: a flag changed")
    errs += [f"2 new event {ev} without a frozen origin" for ev in Lnew["event_types"] if ev not in F["event_types"]]
    # every channel keeps its events, its page/dedup description and its legacy topics (3: topic -> owner channel follows the rename)
    for o, c in F["channels"].items():
        n = new_of.get(o)
        nc = Lnew["channels"].get(n) if n else None
        if nc is None:
            continue
        if sorted(nc["events"]) != sorted(c["events"]):
            errs.append(f"3 {o} -> {n}: events differ")
        if nc["legacy_topics"] != c["legacy_topics"] or nc["page"] != c["page"] or nc["dedup"] != c["dedup"] or nc["category"] != c["category"]:
            errs.append(f"3 {o} -> {n}: topics, page, dedup or category differ")
        if o != n and o not in nc.get("legacy_names", []):
            errs.append(f"3 {n} does not declare its former name {o} (legacy_names)")
    # 5 errors-only, classifiers, host split and host-level rules unchanged; scalar channel references follow the rename
    for k in ("errors_only", "classifiers", "deploy_grace", "retired", "held", "unrouted_tag", "producers"):
        if F.get(k) != Lnew.get(k):
            errs.append(f"5 {k} changed")
    fh, nh = F["hosts"], Lnew["hosts"]
    for k in ("split_topics", "event_types", "also_base_topics", "category", "source"):
        if fh.get(k) != nh.get(k):
            errs.append(f"5 hosts.{k} changed")
    if {k: v for k, v in fh["host_level"].items() if k != "service_errors_route_to"} != {k: v for k, v in nh["host_level"].items() if k != "service_errors_route_to"}:
        errs.append("5 hosts.host_level changed")
    for path, a, b in [("unrouted_channel", F["unrouted_channel"], Lnew["unrouted_channel"]), ("digest.channel", F["digest"]["channel"], Lnew["digest"]["channel"]),
                       ("hosts.channel", fh["channel"], nh["channel"]), ("host_level.service_errors_route_to", fh["host_level"]["service_errors_route_to"], nh["host_level"]["service_errors_route_to"]),
                       ("per_app_channels.channel", F["per_app_channels"]["channel"], Lnew["per_app_channels"]["channel"])]:
        if new_of.get(a, rename_of(m, a)) != b:
            errs.append(f"5 {path}: {b} != rename({a})")
    if [new_of.get(t) for t in F["telegram_channels"]] != Lnew["telegram_channels"]:
        errs.append("5 telegram_channels do not follow the rename")
    if {k: v for k, v in F["digest"].items() if k != "channel"} != {k: v for k, v in Lnew["digest"].items() if k != "channel"}:
        errs.append("5 digest changed")
    return errs

perr = parity(FROZEN, L, MAP)
check("2215 parity 1-5 (total, events, topics, flags, errors-only) against the frozen layout: " + "; ".join(perr[:6]), not perr)
check("2215 the frozen layout is the pre-rename one (c3_obsv_health was the paging stream)", FROZEN["telegram_channels"] == ["c3_obsv_health"] and len(FROZEN["event_types"]) == len(ET))
check("2215 hosts: the former c3_infra_ and host- channels are legacy prefixes", L["hosts"]["legacy_prefixes"] == ["host-", "c3_infra_"])

# 6 tree coverage: every live channel (templates expanded for every declared peer) is in exactly one node, by slug
def tree_rules(nodes, path=()):
    for n in nodes:
        p = path + (n,)
        for r in n.get("members") or []:
            yield p, r
        yield from tree_rules(n.get("children") or [], p)

def place(slug, tree):
    """(path of nodes, rule) of a channel slug: the longest matching prefix (+ suffix) wins; None = UNFILED; 'tie' = two rules equally long."""
    best, key, tie = None, -1, False
    for p, r in tree_rules(tree["nodes"]):
        pre, suf = r.get("prefix"), r.get("suffix", "")
        if pre is None or not slug.startswith(pre) or not slug.endswith(suf) or len(slug) <= len(pre) + len(suf):
            continue
        k = len(pre) + len(suf)
        if k > key:
            best, key, tie = (p, r), k, False
        elif k == key:
            tie = True
    return "tie" if tie else best

SLUG = re.compile(TREE["slug"]["pattern"])
peers = [p["id"] for p in json.load(open(sys.argv[2]))["native"]["mesh_peers"]["peers"] if p.get("status") != "retired"]
live = [n for n in L["channels"] if "<" not in n and n not in TREE["outside"]]
live += [L["hosts"]["channel"].replace("<peer>", p) for p in peers]
bad = [n for n in live if not SLUG.fullmatch(n) or len(n) > TREE["slug"]["max_len"]]
check("6 every live channel slug is lowercase letters, digits and hyphens, at most 64 characters: " + ",".join(bad), live and not bad)
unf = [n for n in live if place(n, TREE) in (None, "tie")]
check("6 every live channel is in exactly one tree node (none UNFILED, no tie): " + ",".join(unf), not unf)
check("6 every declared mesh peer has its HOSTS channel (%d)" % len(peers), peers and all(place(L["hosts"]["channel"].replace("<peer>", p), TREE)[0][-1]["id"] == "c3-infra-hosts" for p in peers))
for tpl, node in (("c3-svc-app-<name>", "c3-svc-apps"), ("c3-svc-web-<name>", "c3-svc-websites")):
    check(f"6 the {tpl} family lands in {node}", place(tpl.replace("<name>", "x-y"), TREE)[0][-1]["id"] == node)
want_folders = {"c3-obsv-alerts-critical": "c3-obsv-alerts", "c3-obsv-engines-backups": "c3-obsv-engines", "c3-obsv-sec-data": "c3-obsv-sec",
                "c3-network-dns": "c3-network", "c3-stores-4-run-dagu": "c3-stores", "c3-bot-1-approvals": "c3-bot", "agent-claude-group": "agents"}
check("6 the requested folders (channel-tree.md): alerts, engines, sec, network, stores, c3-bot, agents", all(place(s_, TREE)[0][-1]["id"] == f for s_, f in want_folders.items()))
ids = [n["id"] for p, _ in tree_rules(TREE["nodes"]) for n in p]
def all_nodes(nodes):
    for n in nodes:
        yield n
        yield from all_nodes(n.get("children") or [])
nids = [n["id"] for n in all_nodes(TREE["nodes"])]
check("6 node ids are unique and every node has a label", len(nids) == len(set(nids)) and all(n.get("label") for n in all_nodes(TREE["nodes"])))
check("6 the requested top level and C3 order: AGENTS, C3-BOT, C3 (INFRA, NETWORK, OBSV, SERVICES, STORES)", [n["label"] for n in TREE["nodes"]] == ["AGENTS", "C3-BOT", "C3"] and [n["label"] for n in TREE["nodes"][2]["children"]] == ["C3-INFRA", "C3-NETWORK", "C3-OBSV", "C3-SERVICES", "C3-STORES"])
cat_p6 = os.path.join(os.path.dirname(sys.argv[1]), "../../../a_solutions/infra-api_cloudy-c3-api/src/code/api/alert-channels.json")
if os.path.exists(cat_p6):
    cat6 = json.load(open(cat_p6))
    rows = cat6["channels"]
    pathed = [r for r in rows if r.get("path")]
    check("6 every catalogue row carries its tree path (%d of %d)" % (len(pathed), len(rows)), len(pathed) == len(rows) and cat6.get("tree", {}).get("nodes") == TREE["nodes"])
    n_apps, n_web = sum(r["kind"] == "app" for r in rows), sum(r["kind"] in ("website", "web-service", "pages") for r in rows)
    leaf = lambda r: (r.get("path") or [None])[-1]
    check("6 counts per folder: every app in SVC-APPS (%d), every website, web service and Pages site in SVC-WEBSITES (%d), each on its own channel" % (n_apps, n_web),
          sum(leaf(r) == "SVC-APPS" and r["kind"] == "app" for r in rows) == n_apps and sum(leaf(r) == "SVC-WEBSITES" and r["kind"] in ("website", "web-service", "pages") for r in rows) == n_web
          and len({r["channel"] for r in rows if r["kind"] in ("app", "website", "web-service", "pages")}) == n_apps + n_web)
    check("6 the only other rows in the service folders are infra topics that join an app channel (cloud-sa-notifications)", all(r["kind"] == "infra" and r["channel"].startswith("c3-svc-app-") for r in rows if leaf(r) in ("SVC-APPS", "SVC-WEBSITES") and r["kind"] not in ("app", "website", "web-service", "pages")))
else:
    print("  skip a_solutions not checked out: catalogue tree paths and folder counts not checked")

# the shared fixture (#2215) is generated with the declaration and agrees with the provisioner's implementation of the tree rules
import subprocess
gen = os.path.join(os.path.dirname(sys.argv[3]), "..", "gen-chat-tree-fixture.py")
r = subprocess.run([sys.executable, "-I", gen, "--check"], capture_output=True, text=True)
check("2215 the shared tree fixture (1_cloud-configs/src/test/fixtures/chat-tree-fixture.json) is fresh: " + (r.stdout + r.stderr).strip()[-120:], r.returncode == 0)
FX = json.load(open(os.path.join(os.path.dirname(sys.argv[3]), "chat-tree-fixture.json")))
check("2215 the fixture carries the declared tree, a seven-level tree and its roll-up rows", FX["tree"]["nodes"] == TREE["nodes"] and len(FX["seven_level"]["rows"]) > 7 and any(x["kind"] == "folder" and x["breadcrumb"] for x in FX["seven_level"]["rows"]))
check("2215 the fixture placements equal this test's reference placement", all((place(c["slug"], TREE) or [None])[0] is None and c["path"] is None or [n["id"] for n in place(c["slug"], TREE)[0]] == c["path"] for c in FX["cases"]))
mmp_p = os.path.join(os.path.dirname(sys.argv[1]), "../../../a_solutions/user-comm_chat-mattermost/src/code/mm-provision.py")
if os.path.exists(mmp_p):
    import importlib.util, types
    sys.dont_write_bytecode = True                                   # never leave a __pycache__ in the containers checkout
    sys.modules.setdefault("requests", types.ModuleType("requests"))
    spec = importlib.util.spec_from_file_location("mmp2215", mmp_p); MMP = importlib.util.module_from_spec(spec); spec.loader.exec_module(MMP)
    check("2215 mm-provision's projection names equal the fixture (tree order)", list(MMP.tree_categories(FX["tree"]).items()) == [tuple(x) for x in FX["categories"]])
    check("2215 mm-provision places and titles every fixture case as the fixture does", all((MMP.tree_category(c["slug"], FX["tree"]) == (c["category"] or "UNFILED")) and MMP.tree_display(c["slug"], FX["tree"], c.get("label")) == c["display"] for c in FX["cases"]))
    check("2215 mm-provision agrees on the seven-level tree", list(MMP.tree_categories(FX["seven_level"]["tree"]).items()) == [tuple(x) for x in FX["seven_level"]["categories"]])
else:
    print("  skip a_solutions not checked out: mm-provision against the shared tree fixture not checked")

# 8 mutations: each must turn the parity red (a parity that cannot fail proves nothing)
import copy
def mutant(f):
    F2, L2, M2 = copy.deepcopy(FROZEN), copy.deepcopy(L), copy.deepcopy(MAP)
    f(F2, L2, M2)
    return parity(F2, L2, M2)
muts = {
    "a mapping row dropped": lambda F2, L2, M2: M2["channels"].pop("c3_stores_ghcr"),
    "two rows pointed at one slug": lambda F2, L2, M2: M2["channels"].__setitem__("c3_stores_ghcr", "c3-stores-2-build-gha"),
    "one page flag changed": lambda F2, L2, M2: L2["event_types"]["host.disk_over_90"].__setitem__("page", False),
    "an event routed to another channel": lambda F2, L2, M2: L2["event_types"]["dns.resolution_failed"].__setitem__("channel", "c3-network-edge"),
    "an errors-only rule changed": lambda F2, L2, M2: L2["errors_only"]["drop_when_clean"].pop(),
    "a legacy topic lost": lambda F2, L2, M2: L2["channels"]["c3-network-mesh"]["legacy_topics"].clear(),
    "the paging stream not renamed for Telegram": lambda F2, L2, M2: L2.__setitem__("telegram_channels", ["c3_obsv_health"]),
}
for name, f in muts.items():
    check(f"8 mutation is caught: {name}", len(mutant(f)) > 0)
check("8 mutation is caught: a channel moved out of the tree (UNFILED)", place("c3-obsv-misc-x", TREE) is None and place("c3_obsv_health", TREE) is None)

check("8 mutation is caught: a created channel dropped from the mapping", len(mutant(lambda F2, L2, M2: M2["created"].pop("c3-network-caddy"))) > 0)
check("8 mutation is caught: a created channel given a former name", len(mutant(lambda F2, L2, M2: L2["channels"]["c3-network-caddy"]["legacy_names"].append("c3_network_caddy"))) > 0)

# ── #2243 the owner's full tree of 2026-12-23 (1_cloud-configs/src/test/fixtures/channel-tree-full-2243.txt, copy of the ticket asset) ──
FULL = {}
for line in open(os.path.join(os.path.dirname(sys.argv[3]), "channel-tree-full-2243.txt")).read().splitlines()[1:]:
    sec, sep, rest = line.partition(": ")
    if sep and sec.replace(" > ", "").replace("-", "").isupper():
        for slug in rest.split(", "):
            FULL[slug.strip()] = [x.strip() for x in sec.split(" > ")]
check("2243 the full tree fixture lists the owner's channels (%d)" % len(FULL), len(FULL) >= 71)
import importlib.util                                                 # the fixture generator's reference display rule (the clients implement the same)
sys.dont_write_bytecode = True                                       # never leave a __pycache__ beside the generator
spec_g = importlib.util.spec_from_file_location("genfx2243", gen); GEN = importlib.util.module_from_spec(spec_g); spec_g.loader.exec_module(GEN)
agents_dm = {"agent-c3-bot"} | {f"agent-{b}-bot" for b in ("claude", "goose", "hermes")}
declared = set(n for n in L["channels"] if "<" not in n) | {L["hosts"]["channel"].replace("<peer>", p) for p in peers} | set(MAP["agents"].values()) | set(MAP["groups"].values()) | agents_dm
svc = lambda n: n.startswith("c3-svc-app-") or n.startswith("c3-svc-web-")
miss = [n for n in FULL if n not in declared and not svc(n)]
check("2243 every channel of the owner's full tree is declared (layout, host peers, agent groups, C3-BOT topics, agent DMs): " + ",".join(miss), not miss)
def folder_of(n):
    if n in agents_dm:
        return ["AGENTS"]
    hit = place(n, TREE)
    return [x["label"] for x in hit[0]] if hit and hit != "tie" else None
wrong = [f"{n}:{folder_of(n)}!={want}" for n, want in FULL.items() if folder_of(n) != want]
check("2243 every channel of the owner's full tree is filed in the owner's folder: " + ";".join(wrong[:6]), not wrong)
lab = {"c3-svc-web-chat-mesh-diegonmarcos-com": "chat.mesh.diegonmarcos.com", "c3-svc-web-mail-diegonmarcos-com": "mail.diegonmarcos.com"}
ex = {"c3-infra-host-oci-apps": "C3-Infra: Host-oci-apps", "c3-svc-web-mail-diegonmarcos-com": "Svc-Web: mail.diegonmarcos.com", "c3-bot-1-approvals": "C3-Bot: 1-Approvals",
      "c3-network-dns": "C3-Network: DNS", "c3-network-caddy": "C3-Network: Caddy", "c3-infra-vps-cloud-mesh": "C3-Infra: Vps-cloud-mesh", "c3-stores-1-src-commits": "C3-Stores: 1-Src-commits",
      "c3-obsv-check-sec-scanners": "C3-Obsv: Check-sec-scanners", "c3-svc-app-apk": "Svc-App: apk", "agent-claude-group": "Agent: claude-group"}
bad_d = [f"{n}={GEN.display(n, TREE, lab.get(n))}" for n, want in ex.items() if GEN.display(n, TREE, lab.get(n)) != want]
check("2243 display names follow '<Section>: <Name>' as in the owner's tree: " + ";".join(bad_d), not bad_d)
nod = [n for n in FULL if n not in agents_dm and not (GEN.display(n, TREE, lab.get(n)) or "").count(": ")]
check("2243 every non-DM channel of the full tree has a '<Section>: <Name>' display: " + ",".join(nod), not nod)
check("2243 the AGENTS direct messages carry 'Agent: <name>' labels", all(r.get("label", "Agent: ").startswith("Agent: ") and r.get("display", "Agent: ").startswith("Agent: ") for r in TREE["nodes"][0]["members"]))

# ── #2243 default rule: every channel belongs to a group and a project ──
def assignment(n, tree):
    """(project, group) of a channel slug: the top-level node's project and the filing node's label; outside channels take the declared pair."""
    A = tree.get("assignment") or {}
    if n in tree.get("outside", []):
        return (A.get("outside_project"), A.get("outside_group"))
    hit = place(n, tree)
    if not hit or hit == "tie":
        return (None, None)
    return (hit[0][0].get("project"), hit[0][-1].get("label"))
check("2243 the assignment rule is declared (project of the top-level node, group of the filing node, outside pair)",
      TREE.get("assignment", {}).get("project_of") == "top_level_node" and TREE["assignment"].get("group_of") == "filing_node" and TREE["assignment"].get("outside_project") and TREE["assignment"].get("outside_group"))
projs = [n.get("project") for n in TREE["nodes"]]
check("2243 every top-level node declares a unique project: " + str(projs), all(projs) and len(set(projs)) == len(projs))
every = sorted(set(live) | set(MAP.get("created", {})) | set(MAP["agents"].values()) | set(MAP["groups"].values()) | set(TREE["outside"]) | {n for n in FULL if svc(n)})
noas = [n for n in every if None in assignment(n, TREE)]
check("2243 every declared channel (%d) has a group and a project: %s" % (len(every), ",".join(noas)), every and not noas)
T2 = copy.deepcopy(TREE); T2["nodes"][2].pop("project")
check("2243 mutation is caught: a top-level node without its project leaves its channels unassigned", None in assignment("c3-network-caddy", T2))
check("2243 mutation is caught: an unfiled channel has no group", None in assignment("c3-misc-x", TREE))
if os.path.exists(chat_p):
    EXC = {e["name"]: e for e in json.load(open(chat_p))["alert_routing"]["extra_channels"]}
    lost = [n for n in MAP.get("created", {}) if n not in EXC or EXC[n].get("display") != GEN.display(n, TREE)]
    check("2243 Cloud Chat creates every new channel of the full tree (alert_routing.extra_channels, display from the tree): " + ",".join(lost), MAP.get("created") and not lost)
if os.path.exists(cat_p6):
    rows_na = [r["id"] for r in rows if not r.get("chat_project") or not r.get("chat_group") or (r.get("chat_project"), r.get("chat_group")) != assignment(r["channel"], TREE)]
    check("2243 every catalogue row carries its chat_project and chat_group (%d rows): %s" % (len(rows), ",".join(rows_na[:5])), not rows_na)
    check("2243 the catalogue has at least 35 c3 rows and 224 rows, legacy_ids on every row", sum(r["kind"] == "c3-channel" for r in rows) >= 35 and len(rows) >= 224 and all(isinstance(r.get("legacy_ids"), list) for r in rows))
    have = {r["channel"] for r in rows}                                # apk and desktop-binaries are the owner's pattern examples of SVC-APPS (channel-tree.md), not app labels
    check("2243 the owner's service channels exist in the catalogue: " + ",".join(n for n in FULL if svc(n) and n not in have and n not in ("c3-svc-app-apk", "c3-svc-app-desktop-binaries")),
          all(n in have for n in FULL if svc(n) and n not in ("c3-svc-app-apk", "c3-svc-app-desktop-binaries")))

print("FAILED" if fails else "PASS", len(fails))
sys.exit(1 if fails else 0)
PY
