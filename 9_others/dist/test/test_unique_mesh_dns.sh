#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_unique_mesh_dns.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2166: a mesh DNS name is declared by ONE container. cloudy-ai-embeddings-api declared the same name on its front and its
# backend, so the zone/hickory record was derived twice. Reads the generated consolidated data: within a service, `all_dns`
# has no repeated name, and no name is claimed by two services. Mutations: a repeated name, a name shared by two services.
set -u
ROOT="$(cd "$(dirname "$0")" && pwd)"
while [ ! -f "$ROOT/mesh.json" ] && [ "$ROOT" != "/" ]; do ROOT="$(dirname "$ROOT")"; done
F="$ROOT/1_cloud-configs/dist/_cloud-data-consolidated.json"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
chk() { python3 -I - "$1" <<'PY'
import json, sys, collections
d = json.load(open(sys.argv[1])); p = []; owner = collections.defaultdict(set)
for n, s in d["services"].items():
    ad = s.get("all_dns") or []
    for k, v in collections.Counter(ad).items():
        if v > 1: p.append("%s declares %s %d times" % (n, k, v))
    for k in set(ad): owner[k].add(n)
for k, v in owner.items():
    if len(v) > 1: p.append("%s is claimed by %s" % (k, sorted(v)))
print("; ".join(p) or "ok")
PY
}
pass=0; fail=0
ck() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "  ok   $1"; else fail=$((fail+1)); echo "  FAIL $1 (want '$3', got '$2')"; fi; }
ck "every mesh DNS name is declared once" "$(chk "$F")" ok
python3 -I - "$F" "$W/a.json" "$W/b.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); s = d["services"]
k = next(n for n in s if s[n].get("all_dns"))
x = json.loads(json.dumps(d)); x["services"][k]["all_dns"].append(x["services"][k]["all_dns"][0]); json.dump(x, open(sys.argv[2], "w"))
o = next(n for n in s if n != k and s[n].get("all_dns"))
y = json.loads(json.dumps(d)); y["services"][o]["all_dns"].append(s[k]["all_dns"][0]); json.dump(y, open(sys.argv[3], "w"))
PY
ck "mutation: a repeated name is refused" "$(chk "$W/a.json" | grep -c 'times')" 1
ck "mutation: a name shared by two services is refused" "$(chk "$W/b.json" | grep -c 'is claimed by')" 1
echo "unique-mesh-dns: passed $pass, failed $fail"; [ "$fail" -eq 0 ]
