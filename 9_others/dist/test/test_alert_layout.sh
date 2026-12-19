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
#             c3_obsv_health stream (the paging stream) goes to Telegram
#  per rule : a real error pages, a noise case does not, a retired peer is
#             suppressed, an unknown message is routed to c3_stores_dagu 'unrouted'
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
exec python3 -I - "$ROOT/1_cloud-configs/src/inputs/notify-policy.json" "$ROOT/1_cloud-configs/dist/_cloud-data-consolidated.json" <<'PY'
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
    want_t = {t: (n.replace("app-<name>", "app-cloud-superapp")) for n, c in CH.items() for t in c["legacy_topics"] if t != "all"}
    check("Cloud Chat alert_routing.topic_channels equals the alert_layout topic mapping (names and topics)", RT == want_t)
else:
    print("  skip a_solutions not checked out: Cloud Chat routing parity not checked")
check("every legacy channel keeps a destination: " + ",".join(t for t in LEGACY if t not in mapped), all(t in mapped for t in LEGACY))
check("every event type names a declared channel", all(e["channel"] in CH or e["channel"] == "app-<name>" for e in ET.values()))
check("every channel event is a declared event type", all(ev in ET for c in CH.values() for ev in c["events"]))
check("every event type is listed by its channel", all(n in CH[e["channel"]]["events"] for n, e in ET.items() if e["channel"] in CH))
check("per-app and per-site channels cover the app and site event types", set(L["per_app_channels"]["event_types"]) <= set(ET))
check("every classifier targets a declared event type", all(ev in ET for _, ev in rules))
check("unrouted sink is a declared channel and event", L["unrouted_channel"] in CH and "unrouted" in ET)
check("telegram only for the paging stream c3_obsv_health", L["telegram_channels"] == ["c3_obsv_health"])
check("paging events land on c3_obsv_health or are the disk-over-90 exception",
      all(e["channel"] == "c3_obsv_health" or n == "host.disk_over_90" for n, e in ET.items() if e["page"]))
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
check("hosts: one c3_infra_<peer> channel per declared peer, category C3 Infra, event types exist", L["hosts"]["category"] == "C3 Infra" and L["hosts"]["channel"] == "c3_infra_<peer>" and all(e in ET for e in L["hosts"]["event_types"]) and set(L["hosts"]["split_topics"]) <= set(mapped))
# #2211 P4a/P4b: a host channel carries ONLY host-level issues, its display name follows 'C3 Infra: <peer>'
HL = L["hosts"]["host_level"]
def rx(p): return re.compile(p[4:], re.I) if p.startswith("(?i)") else re.compile(p)
def host_level(topic, title, body=""):
    return topic in HL["always_topics"] or any(rx(p).search(title + "\n" + body) for p in HL["match"])
check("hosts: display name is 'C3 Infra: <peer>'", L["hosts"]["display"] == "C3 Infra: {peer}")
check("host-level: a nix / home-manager switch failure lands in the host channel", host_level("health_resources", "[oci-apps] home-manager switch FAILED", "activation script exited 1"))
check("host-level: a container deployment error lands in the host channel", host_level("health_resources", "[oci-apps] Deploy FAILED", "compose up refused the stack"))
check("host-level: an outdated / missing container (drift) item lands in the host channel", host_level("health_containers", "[oci-mail] Container drift", "3 outdated containers: caddy, db, maddy") and host_level("health_containers", "[oci-mail] missing container maddy", ""))
check("host-level: OS issues (disk, memory, kernel, systemd, journal) and tier1 land in the host channel", all(host_level(t, ti, b) for t, ti, b in [("health_resources", "[oci-apps] Disk 94%", ""), ("health_resources", "[oci-apps] Memory pressure", ""), ("logs_journal", "[arm-server-1] unit failed", ""), ("health_resources", "[web-server] Tier-1 CIRCUIT OPEN: stalwart", ""), ("health_resources", "[oci-apps] kernel: oom-killer", "")]))
check("host-level: a service error NEVER lands in a host channel (container unhealthy, endpoint down, app crash, http 5xx)", not any(host_level("health_containers" if i % 2 else "health_resources", ti, b) for i, (ti, b) in enumerate([("[oci-apps] Container webmail unhealthy", "healthcheck failing"), ("[oci-apps] Service Endpoint DOWN", "https://ide.diegonmarcos.com/ HTTP 502"), ("[oci-mail] stalwart crash loop", "panic in handler"), ("[oci-apps] mattermost-bots restarting", "exit 1")])))
check("host-level: the service-error destination is the consolidated stream", HL["service_errors_route_to"] == "c3_obsv_health" and HL["service_errors_route_to"] in CH)
check("host-level: the nix switch, deploy and drift events are declared host events on the host channel and none pages", {"host.nix_switch_failed", "host.deploy_failed", "host.container_drift"} <= set(L["hosts"]["event_types"]) and all(ET[e]["channel"] == "c3_infra_<peer>" and not ET[e]["page"] for e in ("host.nix_switch_failed", "host.deploy_failed", "host.container_drift")))
chat_p2 = os.path.join(os.path.dirname(sys.argv[1]), "../../../a_solutions/user-comm_chat-mattermost/build.json")
if os.path.exists(chat_p2):
    CH_H = json.load(open(chat_p2))["alert_routing"]["hosts"]
    check("host-level: Cloud Chat routes with exactly the declared host_level and display", CH_H.get("host_level") == {k: HL[k] for k in ("always_topics", "match")} and CH_H.get("display") == L["hosts"]["display"])
else:
    print("  skip a_solutions not checked out: Cloud Chat host-level parity not checked")
check("unknown message is routed to c3_stores_dagu as unrouted", classify("something nobody declared") == "unrouted" and ET["unrouted"]["channel"] == "c3_stores_dagu" and ET["unrouted"]["tag"] == "unrouted")

print("FAILED" if fails else "PASS", len(fails))
sys.exit(1 if fails else 0)
PY
