#!/usr/bin/env python3

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/scripts/cloud-decl-apply.py
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

"""#2468 Apply a structured change list from the C3 app's DNS / Caddy editors to the declarations (never a raw patch).

  cloud-decl-apply.py --target caddy|dns-mesh|dns-public --root <checkout> --base-sha <sha> --request-id <id>
      ops come from env DECL_OPS: [{"op": "record_set", "key": "<id of data/routing_decl.json>", "fields": {"value": "..."}}]
  cloud-decl-apply.py --target dns-mesh --root <checkout> --release      remove the pending marker (the confirmed mesh DNS step)

Refused: a delete, a base_sha that is not on main or whose declaration files changed since (ids are positions in THOSE files),
an invalid or ungated result, and any changed path outside the target's allowlist. It writes the working tree only; the
workflow commits the files it prints. caddy and dns-mesh run in cloudy-u-containers, dns-public in cloudy-t-infra.
Tested by 9_others/test/test_decl_apply.sh.
"""
import argparse, json, os, re, subprocess, sys

HICKORY = "infra-net_hickory-dns/build.json"
CADDY = "infra-sec_caddy/build.json"
CF_DIR = "c_vps/ba-clo_cloudflare"
CF = CF_DIR + "/src/terraform.json"
MARKER = {"dns-mesh": "infra-net_hickory-dns/dns-apply-pending", "dns-public": CF_DIR + "/dns-apply-pending"}
ALLOW = {
    "caddy": r"[a-z0-9][a-z0-9_-]*/build\.json",
    "dns-mesh": r"infra-net_hickory-dns/(build\.json|dns-apply-pending)",
    "dns-public": r"c_vps/ba-clo_cloudflare/(src/terraform\.json|dist/terraform\.json|dns-apply-pending)",
}
OPS = {"caddy": ("route_set", "gate_add"), "dns-mesh": ("record_add", "record_set", "setting_set"), "dns-public": ("record_add", "record_set")}
GATED = ("two_factor", "bearer", "ntfy-3tier")
OPEN = ("none", "bypass")
CF_LISTS = {"a_records": "A", "cname_records": "CNAME", "txt_records": "TXT", "dkim_records": "TXT", "ses_dkim_cnames": "CNAME",
            "caa_records": "CAA", "srv_records": "SRV", "ses_verification": "TXT", "ses_mail_from_mx": "MX"}
CF_ADD = ("a_records", "cname_records", "txt_records")
PUBLIC_TLDS = "com net org app io dev co eu fr info xyz cloud me".split()


class Refused(Exception):
    pass


def git(root, *a):
    return subprocess.run(["git", "-C", root, *a], capture_output=True, text=True)


def read(root, rel):
    with open(os.path.join(root, rel), encoding="utf-8") as f:
        return f.read()


def write(root, rel, text):
    with open(os.path.join(root, rel), "w", encoding="utf-8") as f:
        f.write(text)


# ── JSON positions: edit values in place, so the diff is only what was asked ──
_WS = re.compile(r"\s*")


def span(text, path, at=0):
    """(start, end) character offsets of the value at [path] (keys and indexes)."""
    at = _WS.match(text, at).end()
    if not path:
        return at, json.JSONDecoder().raw_decode(text, at)[1]
    for key, start in members(text, at):
        if key == path[0]:
            return span(text, path[1:], start)
    raise Refused("not found in the declaration: %s" % path[0])


def members(text, at):
    """(key or index, value offset) of the object or array opening at text[at]."""
    obj, n = text[at] == "{", 0
    i = _WS.match(text, at + 1).end()
    while text[i] not in "}]":
        if obj:
            key, i = json.JSONDecoder().raw_decode(text, i)
            i = _WS.match(text, _WS.match(text, i).end() + 1).end()
        else:
            key, n = n, n + 1
        yield key, i
        i = _WS.match(text, json.JSONDecoder().raw_decode(text, i)[1]).end()
        if text[i] == ",":
            i = _WS.match(text, i + 1).end()


def dumps(v):
    return json.dumps(v, ensure_ascii=False)


def indent_of(text, at):
    return text[text.rfind("\n", 0, at) + 1:at]


def set_member(text, path, key, value):
    a, b = span(text, path)
    have = dict(members(text, a))
    if key in have:
        x, y = span(text, path + [key])
        return text[:x] + dumps(value) + text[y:]
    last = list(have)[-1]
    x, y = span(text, path + [last])
    head = text.rfind('"%s"' % last, a, x)
    sep = ",\n" + indent_of(text, head) if indent_of(text, head).isspace() else ", "
    return text[:y] + sep + dumps(key) + ": " + dumps(value) + text[y:]


def prepend(text, path, entry):
    """[entry] as the first item of the array at [path], in the style (one line or block) of the item it goes before."""
    a, b = span(text, path)
    first = next(iter(members(text, a)), None)
    if first is None:
        return text[:a] + "[" + dumps(entry) + "]" + text[b:]
    at = first[1]
    pad = indent_of(text, at)
    old = text[at:span(text, path + [0])[1]]
    if "\n" in old:
        new = json.dumps(entry, ensure_ascii=False, indent=2).replace("\n", "\n" + pad)
    else:
        new = "{ " + ", ".join("%s: %s" % (dumps(k), dumps(v)) for k, v in entry.items()) + " }"
    return text[:at] + new + ",\n" + pad + text[at:]


def typed(old, raw, field):
    """[raw] (a string from the app) as the type the declaration holds."""
    if isinstance(old, bool) or field == "proxied":
        if raw not in ("true", "false"):
            raise Refused("%s must be true or false" % field)
        return raw == "true"
    if isinstance(old, int) or field in ("ttl", "priority", "weight", "port"):
        if not re.fullmatch(r"-?\d+", raw):
            raise Refused("%s must be a number" % field)
        return int(raw)
    return raw


# ── validation (the server's own: the app's is never trusted) ──
def ipv4(s):
    return bool(re.fullmatch(r"(25[0-5]|2[0-4]\d|1?\d?\d)(\.(25[0-5]|2[0-4]\d|1?\d?\d)){3}", s))


def ipv6(s):
    import ipaddress
    try:
        return ipaddress.ip_address(s).version == 6
    except ValueError:
        return False


def private(s):
    import ipaddress
    try:
        a = ipaddress.ip_address(s)
    except ValueError:
        return False
    return a in ipaddress.ip_network("100.64.0.0/10") or a.is_private


def valid_name(n):
    if n in ("@", "*"):
        return True
    n = n[2:] if n.startswith("*.") else n
    return 0 < len(n) <= 253 and all(re.fullmatch(r"[a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?", x) for x in n.split("."))


def check_record(zone, mesh, name, rtype, value):
    if not valid_name(name):
        raise Refused("record name '%s' is not a valid DNS name" % name)
    if rtype == "A" and value and not ipv4(value):
        raise Refused("A value '%s' is not an IPv4 address" % value)
    if rtype == "AAAA" and value and not ipv6(value):
        raise Refused("AAAA value '%s' is not an IPv6 address" % value)
    if rtype == "CNAME" and not valid_name(value.rstrip(".")):
        raise Refused("CNAME target '%s' is not a valid name" % value)
    if rtype == "TXT" and not value.strip():
        raise Refused("TXT value is empty")
    if mesh:
        domain = zone.split("mesh.", 1)[-1]
        if name.endswith(".") or ("." in name and name.rsplit(".", 1)[-1] in PUBLIC_TLDS) or name == domain or name.endswith("." + domain):
            raise Refused("a mesh name is never absolute or under a public TLD: %s" % name)
        if rtype in ("A", "AAAA") and not private(value):
            raise Refused("mesh record %s points at a public address %s" % (name, value))
        v = value.rstrip(".")
        if rtype == "CNAME" and v.rsplit(".", 1)[-1] in PUBLIC_TLDS and not v.endswith(zone):
            raise Refused("a mesh name is never an alias of a public name (%s)" % value)
    else:
        label = name[2:] if name.startswith("*.") else name
        if (label == "mesh" or label.endswith(".mesh") or ".mesh." in label) and not (rtype == "TXT" and value.startswith("private-namespace:")):
            raise Refused("'%s' is a mesh name: mesh names are never under a public TLD" % name)


def check_zone(records, touched, zone):
    """[records] = (name, type, value) of the whole zone after the change; [touched] = the ones this change wrote."""
    for r in touched:
        same = [o for o in records if o[0] == r[0]]
        if same.count(r) > 1:
            raise Refused("duplicate record %s %s %s in %s" % (*r, zone))
        if len(same) > 1 and any(o[1] == "CNAME" for o in same):
            raise Refused("%s has a CNAME and another record in %s: a CNAME stands alone" % (r[0], zone))


def index(key, prefix, items):
    m = re.fullmatch(re.escape(prefix) + r":(\d+)", key)
    if not m or int(m.group(1)) >= len(items):
        raise Refused("unknown record %s" % key)
    return int(m.group(1))


# ── the three targets: each returns {file: new text} ──
def plan_mesh(root, ops):
    text = read(root, HICKORY)
    touched = []
    for o in sorted(ops, key=lambda o: o["op"] == "record_add"):   # sets first: an add shifts the positions
        d, f, key = json.loads(text)["dns"], o["fields"], o["key"]
        if o["op"] == "setting_set":
            m = re.fullmatch(r"hickory\.(listen_ipv4|listen_ipv6|forwarders|zones)(?:\.(\d+))?", key)
            v = f.get("value", "").strip()
            if not m or set(f) != {"value"}:
                raise Refused("%s is not an editable setting" % key)
            name, n = m.group(1), m.group(2)
            if (name == "listen_ipv6" and not ipv6(v)) or (name != "zones" and not (ipv4(v) or ipv6(v))) or (name == "zones" and not valid_name(v)):
                raise Refused("%s '%s' is not valid" % (name, v))
            path = ["dns", name] + ([int(n)] if n is not None else [])
            a, b = span(text, path)
            if text[a] in "[{":
                raise Refused("%s is not a plain value" % key)
            text = text[:a] + dumps(v) + text[b:]
            continue
        if set(f) - {"name", "type", "value"}:
            raise Refused("unknown field(s): %s" % ", ".join(sorted(set(f) - {"name", "type", "value"})))
        zone = key.split(":")[1] if key.startswith("hickory:") else ""
        if zone not in d["records"] or zone not in d["zones"]:
            raise Refused("unknown zone %s" % zone)
        if o["op"] == "record_add":
            if set(f) != {"name", "type", "value"}:
                raise Refused("a new record needs: name, type, value")
            rec = dict(name=f["name"], type=f["type"], value=f["value"])
            text = prepend(text, ["dns", "records", zone], rec)
        else:
            n = index(key, "hickory:" + zone, d["records"][zone])
            rec = dict(d["records"][zone][n], **f)
            for k, v in f.items():
                text = set_member(text, ["dns", "records", zone, n], k, v)
        if rec["type"] not in ("A", "AAAA", "CNAME", "TXT"):
            raise Refused("record type '%s' is not declarable in %s" % (rec["type"], zone))
        check_record(zone, zone.startswith("mesh."), rec["name"], rec["type"], rec["value"])
        touched.append((zone, (rec["name"], rec["type"], rec["value"])))
    records = json.loads(text)["dns"]["records"]
    for zone, t in touched:
        check_zone([(r["name"], r["type"], r["value"]) for r in records[zone]], [t], zone)
    return {HICKORY: text}


def cf_triple(lname, r, doc):
    value = r.get("content") or r.get("value") or r.get("target") or ((r.get("ip") or doc["proxy_ip"]) if lname == "a_records" else r.get("var", ""))
    return (r.get("name") or r.get("key") or "", CF_LISTS.get(lname, lname), str(value))


def plan_public(root, ops):
    text = read(root, CF)
    domain = json.loads(text)["domain"]
    touched = []
    for o in sorted(ops, key=lambda o: o["op"] == "record_add"):
        doc = json.loads(text)
        dr, f, key = doc["dns_records"], dict(o["fields"]), o["key"]
        if any(k.startswith("_") for k in f):
            raise Refused("documentation keys are not editable")
        if o["op"] == "record_add":
            lname = f.pop("list", "")
            if key != "cloudflare:" + domain or lname not in CF_ADD or not dr.get(lname):
                raise Refused("a record is added to %s of %s only" % (", ".join(CF_ADD), domain))
            shape = dr[lname][0]
            keys = [k for k in shape if not k.startswith("_")]
            missing = [k for k in keys if k != "comment" and not f.get(k, "").strip()]
            if missing or set(f) - set(keys):
                raise Refused("a new record of %s needs exactly: %s" % (lname, ", ".join(keys)))
            rec = {k: (typed(shape[k], f[k], k) if f.get(k, "").strip() else None) for k in keys}
            if "key" in rec and any(r.get("key") == rec["key"] for r in dr[lname]):
                raise Refused("key '%s' is already declared in %s" % (rec["key"], lname))
            text = prepend(text, ["dns_records", lname], rec)
        else:
            m = re.fullmatch(r"cloudflare:(\w+):(\d+)", key)
            if not m or m.group(1) not in CF_LISTS or m.group(1) not in dr:
                raise Refused("unknown record %s" % key)
            lname, n = m.group(1), int(m.group(2))
            single = isinstance(dr[lname], dict)
            if n >= (1 if single else len(dr[lname])):
                raise Refused("unknown record %s" % key)
            path = ["dns_records", lname] + ([] if single else [n])
            old = dr[lname] if single else dr[lname][n]
            extra = set(f) - set(old) - {"ttl", "proxied", "comment"}
            if extra:
                raise Refused("unknown field(s): %s" % ", ".join(sorted(extra)))
            rec = dict(old)
            for k, v in f.items():
                rec[k] = None if (v == "null" and k == "comment") else typed(old.get(k), v, k)
                text = set_member(text, path, k, rec[k])
        name, rtype, value = cf_triple(lname, rec, doc)
        if rec.get("ttl") is not None and rec["ttl"] < 0:
            raise Refused("ttl must not be negative")
        if "name" in rec and rtype in ("A", "CNAME", "TXT"):
            check_record(domain, False, "@" if rec["name"] == domain else rec["name"], rtype, value if "var" not in rec else "var")
        for ip in (rec.get("ip"), rec.get("ip6"), value if rtype in ("A", "AAAA") else None):
            if ip and (not (ipv4(ip) or ipv6(ip)) or private(ip)):
                raise Refused("'%s' is not a public address: a mesh address never belongs in %s" % (ip, domain))
        touched.append((name, rtype, value))
    doc = json.loads(text)
    zone = [cf_triple(k, r, doc) for k, v in doc["dns_records"].items() if not k.startswith("_") for r in (v if isinstance(v, list) else [v])]
    for t in touched:
        if t[1] in ("A", "CNAME", "TXT"):
            check_zone(zone, [t], domain)
    return {CF: text}


def primaries(root):
    """route key (domain, or parent_domain+base_path) -> (service build.json, proxy.primary)."""
    out = {}
    for d in sorted(os.listdir(root)):
        p = os.path.join(root, d, "build.json")
        if not re.fullmatch(r"[a-z0-9][a-z0-9_-]*", d) or not os.path.isfile(p):
            continue
        try:
            pr = json.loads(read(root, d + "/build.json"))["proxy"]["primary"]
            key = pr.get("domain") or (pr.get("parent_domain") or "") + (pr.get("base_path") or "")
        except Exception:
            continue
        if key:
            out[key] = (d + "/build.json", pr)
    return out


def plan_caddy(root, ops):
    routes = primaries(root)
    caddy = read(root, CADDY)
    opened = {e.get("host") for e in json.loads(caddy)["caddy_config"]["edge_auth"]["public_open"]}
    hosts = {pr.get("domain") or pr.get("parent_domain") for _, pr in routes.values()}
    out = {}
    for o in sorted(ops, key=lambda o: o["op"] != "gate_add"):     # gates first: a route may open under one added here
        f = o["fields"]
        if o["op"] == "gate_add":
            host, reason = f.get("host", "").strip(), f.get("reason", "").strip()
            if set(f) - {"host", "reason", "scope"} or f.get("scope", "host") != "host":
                raise Refused("public_open takes host, reason and scope=host")
            if not re.fullmatch(r"[a-z0-9][a-z0-9.-]*\.[a-z]{2,}", host) or host not in hosts:
                raise Refused("'%s' is not a declared route host" % host)
            if host in opened:
                raise Refused("%s is already in public_open" % host)
            if len(reason) < 12:
                raise Refused("public_open needs a reason, at least 12 characters")
            opened.add(host)
            out[CADDY] = prepend(out.get(CADDY, caddy), ["caddy_config", "edge_auth", "public_open"], {"host": host, "scope": "host", "reason": reason})
            continue
        key = o["key"].split(":", 1)[-1]
        if key not in routes:
            raise Refused("%s has no proxy.primary declaration to edit" % o["key"])
        rel, pr = routes[key]
        if not f or set(f) - {"auth", "wg_only", "strip_authorization"}:
            raise Refused("a route takes auth, wg_only, strip_authorization")
        text = out.get(rel) or read(root, rel)
        now = json.loads(text)["proxy"]["primary"]
        new = {}
        for k, v in f.items():
            if k == "auth" and v not in GATED + OPEN:
                raise Refused("auth '%s' is not a declared tier (%s)" % (v, ", ".join(GATED + OPEN)))
            new[k] = v if k == "auth" else typed(False, v, k)
            text = set_member(text, ["proxy", "primary"], k, new[k])
        auth, wg = new.get("auth", now.get("auth")), new.get("wg_only", now.get("wg_only", False))
        host = pr.get("domain") or pr.get("parent_domain")
        if not wg and auth in OPEN and host not in opened:
            raise Refused("ungated public route: %s would be public with auth '%s' and no public_open entry" % (host, auth))
        if now.get("wg_only") and not wg and auth not in GATED:
            raise Refused("%s is mesh-only today: leaving the mesh needs a gate tier (%s)" % (host, ", ".join(GATED)))
        out[rel] = text
    return out


def dist_of_cloudflare(root):
    """dist/terraform.json from src, through the engine's own banner step."""
    lib = os.path.join(root, "9_others/src/inject-header.sh")
    subprocess.run(["bash", "-c", '. "$1"; inject_header "$2" "$3"', "-", lib, CF, CF_DIR + "/dist/terraform.json"],
                   cwd=root, check=True, env=dict(os.environ, REPO_ROOT=os.path.abspath(root), ENGINE_NAME="1_cicd/src/scripts/cloud-ship-terraform-engine.sh"))


def changed(root):
    out = git(root, "status", "--porcelain", "-z", "--untracked-files=all", "--no-renames", "--ignore-submodules=all").stdout
    return sorted(e[3:] for e in out.split("\0") if e)


def check_paths(target, paths, planned):
    for p in paths:
        if p not in planned or not re.fullmatch(ALLOW[target], p):
            raise Refused("non-allowlisted path: %s" % p)


def check_base(root, base, files):
    if not re.fullmatch(r"[0-9a-f]{40}", base) or git(root, "merge-base", "--is-ancestor", base, "HEAD").returncode:
        raise Refused("stale base_sha: %s is not a commit of main" % base[:12])
    for f in files:
        if git(root, "diff", "--quiet", base, "HEAD", "--", f).returncode:
            raise Refused("stale base_sha: main has moved, %s changed since %s (rebuild the app's declarations)" % (f, base[:12]))


def run(target, root, base, request_id, ops_json, release=False, after_plan=None):
    """Plan and write; returns the changed files. [after_plan] is a test hook run before the path check."""
    if target not in ALLOW:
        raise Refused("unknown target %s" % target)
    if changed(root):
        raise Refused("the checkout is not clean: %s" % ", ".join(changed(root)[:5]))
    if release:
        if target != "dns-mesh" or not os.path.exists(os.path.join(root, MARKER[target])):
            raise Refused("no pending mesh DNS change to release")
        os.remove(os.path.join(root, MARKER[target]))
        return changed(root)
    try:
        ops = json.loads(ops_json)
        assert isinstance(ops, list) and 0 < len(ops) <= 50
        for o in ops:
            assert set(o) == {"op", "key", "fields"} and isinstance(o["op"], str) and isinstance(o["key"], str)
            assert isinstance(o["fields"], dict) and all(isinstance(v, str) and len(v) <= 1000 and "\n" not in v for v in o["fields"].values())
    except (ValueError, AssertionError, TypeError):
        raise Refused("ops must be a list of 1..50 {op, key, fields: {name: text}}")
    for o in ops:
        if "delete" in o["op"] or "remove" in o["op"]:
            raise Refused("delete refused: the app's commit path never removes a declaration (%s)" % o["key"])
        if o["op"] not in OPS[target]:
            raise Refused("op %s is not allowed for %s" % (o["op"], target))
    files = {"dns-mesh": [HICKORY], "dns-public": [CF], "caddy": [CADDY]}[target]
    if target == "caddy":
        routes = primaries(root)
        files += [routes[k][0] for k in (o["key"].split(":", 1)[-1] for o in ops) if k in routes]
    check_base(root, base, files)
    new = {"dns-mesh": plan_mesh, "dns-public": plan_public, "caddy": plan_caddy}[target](root, ops)
    new = {f: t for f, t in new.items() if t != read(root, f)}
    if not new:
        raise Refused("nothing differs from the declaration")
    for f, t in new.items():
        json.loads(t)
        write(root, f, t)
    planned = set(new)
    if target in MARKER:
        write(root, MARKER[target], dumps({"request_id": request_id, "base_sha": base, "ops": ops}) + "\n")
        planned.add(MARKER[target])
    if target == "dns-public":
        dist_of_cloudflare(root)
        planned.add(CF_DIR + "/dist/terraform.json")
    if after_plan:
        after_plan()
    out = changed(root)
    check_paths(target, out, planned)
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--target", required=True)
    ap.add_argument("--root", default=".")
    ap.add_argument("--base-sha", default="")
    ap.add_argument("--request-id", default="")
    ap.add_argument("--release", action="store_true")
    a = ap.parse_args()
    if not re.fullmatch(r"[A-Za-z0-9._-]{0,60}", a.request_id):
        sys.exit("::error::REFUSED: request_id")
    try:
        files = run(a.target, a.root, a.base_sha, a.request_id, os.environ.get("DECL_OPS", ""), a.release)
    except Refused as e:
        print("::error::REFUSED: %s" % e)
        sys.exit(1)
    # caddy: the service dists a route change reaches, plus both Caddyfiles; mesh DNS: the hickory zones
    dirs = sorted({f.split("/")[0] for f in files if f.endswith("/build.json")} | ({"infra-sec_caddy", "infra-sec_caddy-public"} if a.target == "caddy" else set()))
    out = os.environ.get("GITHUB_OUTPUT")
    if out:
        with open(out, "a", encoding="utf-8") as f:
            f.write("files=%s\nservices=%s\n" % (" ".join(files), " ".join(dirs) if a.target != "dns-public" and not a.release else ""))
    print("changed: %s" % " ".join(files))


if __name__ == "__main__":
    main()
