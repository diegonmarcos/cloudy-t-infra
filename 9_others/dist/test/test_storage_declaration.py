#!/usr/bin/env python3

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_storage_declaration.py
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

"""#2473 guard: 1_cloud-configs/src/inputs/storage.json is the one storage list C3 renders, so it must be complete and whole.
Every declared bucket, VM disk, cloud drive and endpoint has a unit; every unit carries the full schema and a decision."""
import json, os, sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))


def load(p):
    with open(os.path.join(ROOT, p), encoding="utf-8") as f:
        return json.load(f)


d = load("1_cloud-configs/src/inputs/storage.json")
oci = load("c_vps/vps_oci/src/terraform.json")
gcp = load("c_vps/vps_gcloud/src/terraform.json")
assets = load("1_cloud-configs/src/inputs/fleet-assets.json")
vms = load("1_cloud-configs/dist/_cloud-data-consolidated.json")["vms"]
bad = []

groups = {g["id"]: g["scope"] for g in d["groups"]}
if set(groups.values()) - {s["id"] for s in d["scopes"]}:
    bad.append("a group names an unknown scope")
units = d["units"]
ids = [u["id"] for u in units]
bad += ["duplicate unit id %s" % i for i in sorted(set(ids)) if ids.count(i) > 1]
hosts = set(vms) | {e.get("peer") or e.get("id") for e in assets["electronics"]} | {"oci", "google", "nas"}
FIELDS = {"id", "name", "group", "layer", "kind", "host", "status", "capacity", "redundancy", "backup", "exposure", "decision", "declared_in"}
for u in units:
    i = u.get("id")
    miss = FIELDS - set(u)
    if miss:
        bad.append("%s lacks %s" % (i, sorted(miss)))
        continue
    for field, ok in (("group", groups), ("host", hosts), ("layer", {"L%d" % n for n in range(7)}),
                      ("status", {"live", "unused", "planned"}), ("exposure", {"mesh", "vendor-api", "host-local", "none"})):
        if u[field] not in ok:
            bad.append("%s: unknown %s %r" % (i, field, u[field]))
    if set(u["capacity"]) != {"size_gb", "used_gb", "as_of"}:
        bad.append("%s: capacity must be size_gb, used_gb, as_of" % i)
    if u["backup"].get("target") is not None and u["backup"]["target"] not in ids:
        bad.append("%s: backup target %r is no unit" % (i, u["backup"]["target"]))
    c = u["decision"]
    if c.get("choice") not in ("self-hosted", "public") or not c.get("reason") or not c.get("cost_basis") or "eur_month" not in c:
        bad.append("%s: decision needs choice, reason, eur_month and cost_basis" % i)
    if (u["host"] == "nas") != (u["status"] == "planned"):
        bad.append("%s: the NAS does not exist yet, so its units and only they are planned" % i)
    if u["declared_in"] and not os.path.isfile(os.path.join(ROOT, u["declared_in"])):
        bad.append("%s: declared_in %s does not exist" % (i, u["declared_in"]))

# buckets: terraform <-> declaration, both ways
declared = {b["name"] for b in oci["buckets"]}
listed = {u["name"] for u in units if u.get("kind") == "s3-bucket" and u.get("declared_in")}
bad += ["bucket %s is in terraform but has no storage unit" % n for n in sorted(declared - listed)]
bad += ["bucket unit %s claims terraform but is not there" % n for n in sorted(listed - declared)]

# VM disks: every declared VM has one, with the size terraform declares
disks = {u.get("host"): u["capacity"]["size_gb"] for u in units if u.get("group") == "kernel-host-disks" and u.get("kind") == "block-volume"}
by_alias = {v.get("ssh_alias"): k for k, v in vms.items()}
sizes = {by_alias.get(i["alias"]): i["boot_volume_size_gb"] for i in oci["instances"]}
sizes.update({by_alias.get(i["alias"]): i["disk_size_gb"] for i in gcp["instances"] if "disk_size_gb" in i})
for vm in vms:
    if vm not in disks:
        bad.append("VM %s has no disk unit" % vm)
    elif vm in sizes and disks[vm] != sizes[vm]:
        bad.append("VM %s disk is %s GB, terraform declares %s" % (vm, disks[vm], sizes[vm]))

bad += ["storage backend %s has no unit" % b["id"] for b in assets["storage_backends"] if b["id"] not in ids]
endpoints = {u.get("host") for u in units if u.get("group") == "endpoint-internal"}
bad += ["device %s has no endpoint unit" % (e.get("peer") or e.get("id")) for e in assets["electronics"] if (e.get("peer") or e.get("id")) not in endpoints]

for m in bad:
    print("FAIL: %s" % m)
print("storage declaration: %d units, %d problems" % (len(units), len(bad)))
sys.exit(1 if bad else 0)
