#!/usr/bin/env bash
# #1989: the OCI VM spokes peer directly with each other on wg0 (VM-to-VM traffic, caddy-public -> Stalwart JMAP,
# no longer hairpins through the hub), while clients stay hub-only and the hub peer keeps the whole subnet.
# Static guard (no nix eval): the module source must carry the rule, and the rule applied to the declared
# mesh.peers must produce the expected pairs. Mutation-proven: each rule removed from a copy turns it red.
# Usage: bash 9_others/test/test_wireguard_direct_spoke_peers.sh
set -eu
ROOT="$(cd "$(dirname "$0")" && pwd)"
while [ ! -d "$ROOT/b_infra/_shared/vm-pilot/src/modules/network" ] && [ "$ROOT" != "/" ]; do ROOT="$(dirname "$ROOT")"; done
NIX="$ROOT/b_infra/_shared/vm-pilot/src/modules/network/wireguard.nix"
DATA="$ROOT/b_infra/_shared/vm-pilot/src/modules/_cloud-data-consolidated.json"
pass=0; fail=0
ck() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "  ok   $1"; else fail=$((fail+1)); echo "  FAIL $1 (want '$3', got '$2')"; fi; }

# rules <nix-file>: prints one token per rule the source implements.
rules() { python3 -I - "$1" <<'PY'
import sys, re
s = open(sys.argv[1]).read()
m = re.search(r'directSpokePeers\s*=\s*name:(.*?);\n\n', s, re.S)
body = m.group(1) if m else ""
out = []
if m: out.append("defined")
if re.search(r'meshKey\s*==\s*"wireguard"', body): out.append("wg0-only")
if re.search(r'n\s*!=\s*name', body): out.append("not-self")
if re.search(r'n\s*!=\s*hubName', body): out.append("not-hub")
if re.search(r'\.role or null\)\s*==\s*"spoke"', body): out.append("spokes-only")
if re.search(r'publicKey\s*!=\s*null', body): out.append("needs-key")
if re.search(r'endpoint\s*!=\s*null', body): out.append("needs-endpoint")
if re.search(r'allPeerEntries', body): out.append("from-peers-not-clients")
cfg = re.search(r'mkSpokeConfig\s*=\s*name:(.*?)\n\n', s, re.S)
c = cfg.group(1) if cfg else ""
if "mkPeer hubName hub" in c: out.append("hub-peer-kept")
if "directSpokePeers name" in c: out.append("direct-wired")
print(" ".join(out))
PY
}
WANT="defined wg0-only not-self not-hub spokes-only needs-key needs-endpoint from-peers-not-clients hub-peer-kept direct-wired"
ck "module carries every direct-spoke rule" "$(rules "$NIX")" "$WANT"

# The rule applied to the declared mesh: expected pairs, clients hub-only.
ck "declared mesh yields the three OCI VM pairs and nothing else" "$(python3 -I - "$DATA" <<'PY'
import sys, json
w = json.load(open(sys.argv[1]))["native"]["wireguard"]
peers = w["peers"]; hub = next(p["name"] for p in peers if p["role"] == "hub")
def direct(name):
    return sorted(p["name"] for p in peers if p["name"] != name and p["name"] != hub and p["role"] == "spoke"
                  and p.get("wg_public_key") and (p.get("public_ip") or p.get("endpoint")))
want = {"oci-mail": ["oci-analytics", "oci-apps"], "oci-analytics": ["oci-apps", "oci-mail"], "oci-apps": ["oci-analytics", "oci-mail"]}
got = {n: direct(n) for n in want}
clients = set((w.get("clients") or {}).keys())
ok = got == want and not (clients & {x for v in got.values() for x in v})
print("yes" if ok else "no %r" % got)
PY
)" yes

# Mutations: removing any single rule from a copy must change the rule set (guard goes red).
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mut() { # name sed-expr
  sed "$2" "$NIX" > "$T/m.nix"
  if [ "$(rules "$T/m.nix")" = "$WANT" ]; then fail=$((fail+1)); echo "  FAIL mutation not caught: $1"; else pass=$((pass+1)); echo "  ok   mutation caught: $1"; fi
}
mut "role filter removed (clients/hub would join)" 's/ *&& (v.role or null) == "spoke"//'
mut "wg0-only guard removed (wg-public would mesh)" 's/lib.optionalAttrs (meshKey == "wireguard")/lib.optionalAttrs true/'
mut "hub peer dropped from the spoke config" 's/ *+ mkPeer hubName hub$//'
mut "direct peers not wired into the spoke config" 's/ *+ lib.concatStrings (lib.mapAttrsToList mkPeer (directSpokePeers name))//'
echo "  passed $pass, failed $fail"
[ "$pass" -gt 0 ] && [ "$fail" -eq 0 ]
