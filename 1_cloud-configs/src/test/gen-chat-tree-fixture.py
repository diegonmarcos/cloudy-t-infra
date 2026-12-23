#!/usr/bin/env python3
"""#2215 the ONE shared fixture of the channel tree: generated with the declaration (notify-policy.json#chat_tree) and read by both
clients' tests (Cloud Chat app/products/c3_tree, Cloud C3 Obsv/Alerts) and checked against the provisioner (mm-provision.py), so the
three implementations of the tree rules cannot drift. It carries the declared tree, its flat Mattermost projection (category names in
tree order), expected placements / display names for every live layout channel and for samples of every family, and the folder rows
with their unread and mention roll-up for a channel set, on the real tree and on a SEVEN-level synthetic tree (unlimited is a test).

  python3 gen-chat-tree-fixture.py            write fixtures/chat-tree-fixture.json
  python3 gen-chat-tree-fixture.py --check    exit 1 when the committed fixture differs from a fresh generation

The reference rules (the clients implement the same):
  place      the member rule with the longest matching prefix (+ suffix) wins; a tie or no match = UNFILED
  dm         a direct message is placed by the other user's username (dm_username exact, dm_username_prefix)
  category   the label path without the top-level folder (the folder itself when top-level), joined by separator; longer than
             projection.category_max_len drops leading segments
  display    {rest} after the prefix, {Rest} first word capitalised, {label} the catalogue label, words in upper in capitals
  rows       depth first in declared order; a folder with no channel below it is not drawn; child folders first, then the node's
             own channels (rule order 'slug' by slug, else by display label, case-insensitive); a collapsed folder hides what is
             below it; unread = anything below unread, mentions = the sum below; UNFILED last; indent = min(depth, indent_budget),
             deeper rows carry a breadcrumb of the labels from the budget level down
"""
import json, os, sys

HERE = os.path.dirname(os.path.abspath(__file__))
POLICY = os.path.join(HERE, "..", "inputs", "notify-policy.json")
OUT = os.path.join(HERE, "fixtures", "chat-tree-fixture.json")
INDENT_BUDGET = 5


def paths(nodes, path=()):
    for n in nodes or []:
        p = path + (n,)
        yield p
        yield from paths(n.get("children"), p)


def place(slug, tree):
    best, key, tie = None, -1, False
    for p in paths(tree.get("nodes")):
        for r in p[-1].get("members") or []:
            pre, suf = r.get("prefix"), r.get("suffix") or ""
            if pre is None or not slug.startswith(pre) or not slug.endswith(suf) or len(slug) <= len(pre) + len(suf):
                continue
            k = len(pre) + len(suf)
            if k > key:
                best, key, tie = (p, r), k, False
            elif k == key:
                tie = True
    return None if tie else best


def place_dm(username, tree):
    best, key = None, -1
    for p in paths(tree.get("nodes")):
        for r in p[-1].get("members") or []:
            if r.get("dm_username") == username and len(username) > key:
                best, key = (p, r), len(username)
            elif r.get("dm_username_prefix") and username.startswith(r["dm_username_prefix"]) and len(r["dm_username_prefix"]) > key:
                best, key = (p, r), len(r["dm_username_prefix"])
    return best


def categories(tree):
    sep = tree.get("separator") or " / "
    mx = int((tree.get("projection") or {}).get("category_max_len") or 64)
    out, used = [], set()
    for p in paths(tree.get("nodes")):
        if not p[-1].get("members"):
            continue
        labels = [n["label"] for n in p]
        labels = labels[1:] if len(labels) > 1 else labels
        while len(sep.join(labels)) > mx and len(labels) > 1:
            labels = labels[1:]
        name, n = sep.join(labels)[:mx], 2
        while name.lower() in used:
            name = f"{sep.join(labels)[:mx - 4]} ~{n}"
            n += 1
        used.add(name.lower())
        out.append([p[-1]["id"], name])
    return out


def cap(rest, upper=()):
    parts = rest.split("-")
    for i, w in enumerate(parts):
        if w.isdigit():
            continue
        parts[i] = w.upper() if w in (upper or ()) else w[:1].upper() + w[1:]
        break
    return "-".join(parts)


def display(slug, tree, label=None):
    hit = place(slug, tree)
    if hit is None:
        return None
    r = hit[1]
    rest = slug[len(r["prefix"]):len(slug) - len(r.get("suffix") or "")]
    return (r.get("display") or "{rest}").replace("{Rest}", cap(rest, r.get("upper"))).replace("{rest}", rest).replace("{label}", label or rest)[:64]


def rows(tree, channels, collapsed, budget=INDENT_BUDGET):
    """channels: [{name, label, unread, mentions, dm_username?}] -> the drawn rows (see the module doc)."""
    unfiled = (tree.get("unfiled") or {}).get("label") or "UNFILED"
    at = {}
    for c in channels:
        hit = place(c["name"], tree) or (place_dm(c["dm_username"], tree) if c.get("dm_username") else None)
        at.setdefault(hit[0][-1]["id"] if hit else None, []).append(c)

    def stats(n):
        own = at.get(n["id"], [])
        cnt, unr, men = len(own), any(c["unread"] for c in own), sum(c["mentions"] for c in own)
        for ch in n.get("children") or []:
            a, b, d = stats(ch)
            cnt, unr, men = cnt + a, unr or b, men + d
        return cnt, unr, men

    def order_of(n):
        rule = (n.get("members") or [{}])[0]
        return (lambda c: c["name"]) if rule.get("order") == "slug" else (lambda c: (c["label"].lower(), c["name"]))

    out = []

    def emit(n, depth, labels):
        cnt, unr, men = stats(n)
        if not cnt:
            return
        lab = labels + [n["label"]]
        out.append({"kind": "folder", "node": n["id"], "label": n["label"], "depth": depth, "indent": min(depth, budget),
                    "breadcrumb": " / ".join(lab[budget:]) if depth > budget else "", "collapsed": n["id"] in collapsed,
                    "unread": unr, "mentions": men, "count": cnt})
        if n["id"] in collapsed:
            return
        for ch in n.get("children") or []:
            emit(ch, depth + 1, lab)
        for c in sorted(at.get(n["id"], []), key=order_of(n)):
            out.append({"kind": "channel", "node": n["id"], "name": c["name"], "depth": depth + 1, "indent": min(depth + 1, budget)})

    for n in tree.get("nodes") or []:
        emit(n, 0, [])
    if at.get(None):
        lost = at[None]
        out.append({"kind": "folder", "node": "__unfiled__", "label": unfiled, "depth": 0, "indent": 0, "breadcrumb": "", "collapsed": "__unfiled__" in collapsed,
                    "unread": any(c["unread"] for c in lost), "mentions": sum(c["mentions"] for c in lost), "count": len(lost)})
        if "__unfiled__" not in collapsed:
            for c in sorted(lost, key=lambda c: (c["label"].lower(), c["name"])):
                out.append({"kind": "channel", "node": "__unfiled__", "name": c["name"], "depth": 1, "indent": 1})
    return out


SEVEN = {"version": 1, "separator": " / ", "unfiled": {"id": "unfiled", "label": "UNFILED"}, "nodes": [
    {"id": "l1", "label": "L1", "children": [{"id": "l2", "label": "L2", "children": [{"id": "l3", "label": "L3", "children": [
        {"id": "l4", "label": "L4", "children": [{"id": "l5", "label": "L5", "members": [{"prefix": "d-1-2-3-4-5-"}], "children": [
            {"id": "l6", "label": "L6", "children": [{"id": "l7", "label": "L7", "members": [{"prefix": "d-1-2-3-4-5-6-7-", "order": "slug"}]}]}]}]}]}]}]},
    {"id": "flat", "label": "FLAT", "members": [{"prefix": "f-", "display": "Flat: {Rest}"}]}]}


def build():
    policy = json.load(open(POLICY))
    tree = {k: v for k, v in policy["chat_tree"].items() if k != "_comment"}
    lay = policy["alert_layout"]
    live = [n for n in lay["channels"] if "<" not in n and n not in tree.get("outside", [])]
    samples = (live + [lay["hosts"]["channel"].replace("<peer>", p) for p in ("oci-apps", "gcp-proxy")]
               + [f"c3-bot-{i}-{t}" for i, t in enumerate(["approvals", "questions", "summary", "running", "waiting", "done"], 1)]
               + ["c3-bot--new-topic", "agent-claude-group", "agent-goose-group", "c3-svc-app-cloud-chat", "c3-svc-web-mail",
                  "c3-infra-vps-oci", "c3-infra-check-host-uptime", "c3-obsv-check-alerts-rules", "c3-obsv-analytics-costs",
                  "c3_obsv_health", "app-cloud-chat", "zz-unknown"])
    labels = {"c3-svc-web-mail": "mail.diegonmarcos.com"}
    cases = []
    for s in samples:
        hit = place(s, tree)
        cases.append({"slug": s, "path": [n["id"] for n in hit[0]] if hit else None, "labels": [n["label"] for n in hit[0]] if hit else None,
                      "category": dict(categories(tree)).get(hit[0][-1]["id"]) if hit else None, "display": display(s, tree, labels.get(s)),
                      **({"label": labels[s]} if s in labels else {})})
    dms = []
    for u in ("c3-bot", "cloud-agent-claude", "cloud-agent-hermes", "claude-haiku-ai"):
        hit = place_dm(u, tree)
        dms.append({"dm_username": u, "path": [n["id"] for n in hit[0]] if hit else None, "key": (hit[1].get("key") or "").replace("{rest}", u[len(hit[1].get("dm_username_prefix") or ""):]) if hit else None})
    chans = [{"name": "c3-obsv-alerts-critical", "label": "C3-Obsv: Alerts-critical", "unread": True, "mentions": 2},
             {"name": "c3-obsv-sec-tls", "label": "C3-Obsv: Sec-tls", "unread": True, "mentions": 0},
             {"name": "c3-obsv-sec-audit", "label": "C3-Obsv: Sec-audit", "unread": False, "mentions": 0},
             {"name": "c3-infra-host-oci-apps", "label": "C3-Infra: Host-oci-apps", "unread": False, "mentions": 0},
             {"name": "c3-stores-2-build-gha", "label": "C3-Stores: 2-Build-gha", "unread": True, "mentions": 1},
             {"name": "c3-stores-1-src-commits", "label": "C3-Stores: 1-Src-commits", "unread": False, "mentions": 0},
             {"name": "c3-bot-3-summary", "label": "C3-Bot: 3-Summary", "unread": False, "mentions": 0},
             {"name": "c3-bot-1-approvals", "label": "C3-Bot: 1-Approvals", "unread": True, "mentions": 3},
             {"name": "agent-claude-group", "label": "claude-group", "unread": False, "mentions": 0},
             {"name": "u1__u2", "label": "Cloud agent claude", "unread": True, "mentions": 1, "dm_username": "cloud-agent-claude"},
             {"name": "c3-svc-web-grist", "label": "Svc-Web: sheets.diegonmarcos.com", "unread": False, "mentions": 0},
             {"name": "c3_obsv_health", "label": "C3 Obsv: Health", "unread": True, "mentions": 0}]
    seven_chans = [{"name": "d-1-2-3-4-5-6-7-b", "label": "b", "unread": True, "mentions": 4}, {"name": "d-1-2-3-4-5-6-7-a", "label": "z", "unread": False, "mentions": 0},
                   {"name": "d-1-2-3-4-5-x", "label": "x", "unread": False, "mentions": 1}, {"name": "f-dns", "label": "Flat: Dns", "unread": False, "mentions": 0}]
    return {
        "_comment": "GENERATED by cloudy-t-infra 1_cloud-configs/src/test/gen-chat-tree-fixture.py from notify-policy.json#chat_tree (#2215); never edit. The shared fixture of the channel tree: Cloud Chat (app/products/c3_tree), Cloud C3 Obsv/Alerts and mm-provision.py are tested against it. Rules: see the generator's doc.",
        "version": 1,
        "indent_budget": INDENT_BUDGET,
        "tree": tree,
        "categories": categories(tree),
        "cases": cases,
        "dms": dms,
        "rollup": {"channels": chans, "collapsed": [], "rows": rows(tree, chans, set())},
        "rollup_collapsed": {"channels": chans, "collapsed": ["c3-obsv", "c3-bot"], "rows": rows(tree, chans, {"c3-obsv", "c3-bot"})},
        "seven_level": {"tree": SEVEN, "categories": categories(SEVEN), "channels": seven_chans, "collapsed": [],
                        "rows": rows(SEVEN, seven_chans, set()), "rows_collapsed_l3": rows(SEVEN, seven_chans, {"l3"}),
                        "cases": [{"slug": s, "path": [n["id"] for n in place(s, SEVEN)[0]] if place(s, SEVEN) else None, "display": display(s, SEVEN)}
                                  for s in ("d-1-2-3-4-5-6-7-a", "d-1-2-3-4-5-x", "d-1-2-3-4-x", "f-dns")]},
    }


if __name__ == "__main__":
    text = json.dumps(build(), indent=1, ensure_ascii=False) + "\n"
    if "--check" in sys.argv:
        cur = open(OUT).read() if os.path.exists(OUT) else ""
        if cur != text:
            print("chat-tree-fixture.json is stale: run python3 1_cloud-configs/src/test/gen-chat-tree-fixture.py and commit it")
            sys.exit(1)
        print("chat-tree-fixture.json up to date")
    else:
        open(OUT, "w").write(text)
        print("wrote", OUT)
