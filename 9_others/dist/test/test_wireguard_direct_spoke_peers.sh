#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_wireguard_direct_spoke_peers.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #1989: the OCI VM spokes CAN peer directly with each other on wg0 (VM-to-VM traffic, caddy-public -> Stalwart
# JMAP, no longer hairpins through the hub), while clients stay hub-only and the hub peer keeps the whole subnet.
# That rule sits behind ONE declared switch, default OFF: config.json native.wireguard.direct_spoke_peers ->
# consolidated native.wireguard.direct_spoke_peers -> wireguard.nix directSpokePeersEnabled. Off or absent =
# hub-and-spoke: every spoke's wg0 config has exactly the hub peer. Why a switch: a direct pair works only when
# BOTH ends carry the peer and UDP 51820 is open between the spokes; on 2026-12-01 only oci-apps received the
# peers and lost oci-mail and oci-analytics over the mesh for about 22 hours.
# Static guard (runs without nix): the module source must carry the rule AND the switch, and the rule applied to
# the declared mesh.peers must produce hub-only configs with the switch off/absent and the expected pairs with it
# on. Mutation-proven: each rule removed from a copy, and each switch state flipped, turns it red. When
# nix-instantiate and a nixpkgs lib are present (WG_GUARD_NIXPKGS=<nixpkgs source>), the real module is also
# evaluated (pure eval, no build) for every spoke in both states; without them that part says so and is skipped.
# Usage: bash 9_others/test/test_wireguard_direct_spoke_peers.sh
set -eu
ROOT="$(cd "$(dirname "$0")" && pwd)"
while [ ! -d "$ROOT/b_infra/_shared/vm-pilot/src/modules/network" ] && [ "$ROOT" != "/" ]; do ROOT="$(dirname "$ROOT")"; done
NIX="$ROOT/b_infra/_shared/vm-pilot/src/modules/network/wireguard.nix"
DATA="$ROOT/b_infra/_shared/vm-pilot/src/modules/_cloud-data-consolidated.json"
CONFIG="$ROOT/config.json"
DERIVE="$ROOT/1_cloud-configs/src/derive/cloud-data-config-consolidated.ts"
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
if re.search(r'directSpokePeersEnabled\s*=\s*\(cloudData\.mesh\.direct_spoke_peers or false\)\s*==\s*true\s*;', s): out.append("switch-default-off")
if re.search(r'lib\.optionalAttrs\s*\(meshKey\s*==\s*"wireguard"\s*&&\s*directSpokePeersEnabled\)', body): out.append("switch-gates")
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
WANT="defined wg0-only switch-default-off switch-gates not-self not-hub spokes-only needs-key needs-endpoint from-peers-not-clients hub-peer-kept direct-wired"
ck "module carries every direct-spoke rule and the switch" "$(rules "$NIX")" "$WANT"

ck "the switch comment states the rollout precondition (both ends, UDP 51820, all spokes in one window)" "$(python3 -I - "$NIX" <<'PY'
import sys, re
s = open(sys.argv[1]).read()
m = re.search(r'((?:[ \t]*#[^\n]*\n)+)[ \t]*directSpokePeersEnabled\s*=', s)
c = " ".join(re.sub(r'^[ \t]*#', '', l).strip() for l in (m.group(1) if m else "").splitlines())
need = ["BOTH ends carry the peer", "UDP 51820", "one VM at a time blackholes the pair", "all spokes in one watched window"]
miss = [n for n in need if n not in c]
print("yes" if m and not miss else "no, missing %r" % miss)
PY
)" yes

# The switch is declared in config.json, carried through the deriver, and config and artifact never disagree.
ck "deriver carries the switch and only a literal true turns it on" \
  "$(grep -c 'direct_spoke_peers: native.wireguard?.direct_spoke_peers === true,' "$DERIVE")" 1
ck "config.json declares the switch as a boolean with the precondition next to it; the artifact agrees" "$(python3 -I - "$CONFIG" "$DATA" <<'PY'
import sys, json
c = json.load(open(sys.argv[1]))["native"]["wireguard"]; w = json.load(open(sys.argv[2]))["native"]["wireguard"]
p = []
if not isinstance(c.get("direct_spoke_peers"), bool): p.append("config.json native.wireguard.direct_spoke_peers is not a declared boolean")
d = c.get("direct_spoke_peers_description") or ""
for n in ("BOTH ends carry the peer", "UDP 51820", "one VM at a time blackholes the pair", "ALL spokes in one watched window"):
    if n not in d: p.append("description lacks %r" % n)
# The artifact is regenerated by CI after config.json changes: absent there means off, never on.
if (w.get("direct_spoke_peers") is True) != (c.get("direct_spoke_peers") is True):
    p.append("artifact %r != config %r" % (w.get("direct_spoke_peers"), c.get("direct_spoke_peers")))
print("yes" if not p else "no: " + "; ".join(p))
PY
)" yes

# model <mode> [ignore-switch]: the module's rule applied to the declared mesh with the switch forced to <mode>
# (declared = as the artifact has it). Prints one line per VM spoke: "<spoke>: <peer>=<AllowedIPs> ...", hub first.
model() { python3 -I - "$DATA" "$1" "${2:-}" <<'PY'
import sys, json
w = json.load(open(sys.argv[1]))["native"]["wireguard"]; mode = sys.argv[2]; ignore = sys.argv[3] == "ignore-switch"
if mode == "absent": w.pop("direct_spoke_peers", None)
elif mode == "false": w["direct_spoke_peers"] = False
elif mode == "true": w["direct_spoke_peers"] = True
elif mode == "string-true": w["direct_spoke_peers"] = "true"   # nix: "true" == true is false
elif mode == "one": w["direct_spoke_peers"] = 1                 # nix: 1 == true is false
on = ignore or (w.get("direct_spoke_peers") is True)
peers = w["peers"]; hub = next(p["name"] for p in peers if p["role"] == "hub")
def direct(name):
    if not on: return []
    return sorted(p["name"] for p in peers if p["name"] != name and p["name"] != hub and p["role"] == "spoke"
                  and p.get("wg_public_key") and (p.get("public_ip") or p.get("endpoint")))
by = {p["name"]: p for p in peers}
for s in sorted(p["name"] for p in peers if p["role"] == "spoke"):
    print("%s: %s=%s%s" % (s, hub, w["subnet"], "".join(" %s=%s/32" % (d, by[d]["wg_ip"]) for d in direct(s))))
PY
}
# Hub-only expectation, derived from the declared spokes (every spoke, none hand-listed).
HUBONLY="$(python3 -I - "$DATA" <<'PY'
import sys, json
w = json.load(open(sys.argv[1]))["native"]["wireguard"]; hub = next(p["name"] for p in w["peers"] if p["role"] == "hub")
for s in sorted(p["name"] for p in w["peers"] if p["role"] == "spoke"): print("%s: %s=%s" % (s, hub, w["subnet"]))
PY
)"
NSPOKES="$(printf '%s\n' "$HUBONLY" | grep -c .)"
# Declared topology (#2124: oci-analytics is the wg0 hub, gcp-proxy standby): the spokes are the declared
# non-hub, non-standby OCI VM peers; every peer is exactly one of hub (one), spoke or standby. Derived, not listed.
ck "the declared mesh is one hub plus OCI VM spokes plus standby peers, and the spokes are the OCI VMs that are neither" "$(python3 -I - "$DATA" "$(printf '%s\n' "$HUBONLY" | cut -d: -f1 | paste -sd' ')" <<'PY'
import sys, json
peers = json.load(open(sys.argv[1]))["native"]["wireguard"]["peers"]
roles = [p["role"] for p in peers]
oci_spokes = sorted(p["name"] for p in peers if p["name"].startswith("oci-") and p["role"] not in ("hub", "standby"))
ok = roles.count("hub") == 1 and set(roles) <= {"hub", "spoke", "standby"} and len(oci_spokes) >= 2 and " ".join(oci_spokes) == sys.argv[2]
print("yes" if ok else "no roles=%r oci_spokes=%r module_spokes=%r" % (roles, oci_spokes, sys.argv[2]))
PY
)" yes
DECLARED_ON="$(python3 -I -c 'import sys,json; print("yes" if json.load(open(sys.argv[1]))["native"]["wireguard"].get("direct_spoke_peers") is True else "no")' "$DATA")"
# Switch-on expectation, derived from the declared mesh: hub peer (whole subnet) plus a /32 per other spoke.
ONPAIRS="$(python3 -I - "$DATA" <<'PY'
import sys, json
w = json.load(open(sys.argv[1]))["native"]["wireguard"]; by = {p["name"]: p for p in w["peers"]}
hub = next(p["name"] for p in w["peers"] if p["role"] == "hub")
sp = sorted(p["name"] for p in w["peers"] if p["role"] == "spoke")
for s in sp: print("%s: %s=%s%s" % (s, hub, w["subnet"], "".join(" %s=%s/32" % (d, by[d]["wg_ip"]) for d in sp if d != s)))
PY
)"
# Switch OFF or ABSENT (or anything that is not a literal true): every spoke has exactly the hub peer, no /32.
for m in absent false string-true one; do
  ck "switch $m: every one of the $NSPOKES spokes has exactly the hub peer, no /32 spoke peer" "$(model "$m")" "$HUBONLY"
done
# Switch ON: the direct peers appear as before (#1989), the hub peer is kept with the whole subnet.
ck "switch true: each spoke carries the hub peer plus a /32 for each other spoke" "$(model true)" "$ONPAIRS"
# The mesh as declared today follows the declared switch.
if [ "$DECLARED_ON" = yes ]; then ck "declared mesh (switch on): hub peer plus direct pairs" "$(model declared)" "$ONPAIRS"
else ck "declared mesh (switch off/absent): every spoke has exactly the hub peer" "$(model declared)" "$HUBONLY"; fi
# Mutations of the model: a rule that ignored the switch would not pass the off assertions above.
if [ "$(model false ignore-switch)" = "$HUBONLY" ]; then fail=$((fail+1)); echo "  FAIL mutation not caught: switch ignored while declared off"
else pass=$((pass+1)); echo "  ok   mutation caught: switch ignored while declared off (spokes would get /32 peers)"; fi
if [ "$(model absent)" = "$(model true)" ]; then fail=$((fail+1)); echo "  FAIL mutation not caught: on and absent yield the same configs"
else pass=$((pass+1)); echo "  ok   mutation caught: on and absent yield different configs"; fi

# The rule applied to the declared mesh: expected pairs, clients hub-only (unchanged from #1989: this is the
# candidate set the switch turns on, independent of the switch state).
ck "declared mesh yields the three OCI VM pairs and nothing else (candidate set when the switch is on)" "$(python3 -I - "$DATA" <<'PY'
import sys, json
w = json.load(open(sys.argv[1]))["native"]["wireguard"]
peers = w["peers"]; hub = next(p["name"] for p in peers if p["role"] == "hub")
def direct(name):
    return sorted(p["name"] for p in peers if p["name"] != name and p["name"] != hub and p["role"] == "spoke"
                  and p.get("wg_public_key") and (p.get("public_ip") or p.get("endpoint")))
sp = sorted(p["name"] for p in peers if p["role"] == "spoke")
want = {n: [d for d in sp if d != n] for n in sp}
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
  if cmp -s "$NIX" "$T/m.nix"; then fail=$((fail+1)); echo "  FAIL mutation did not apply (source text changed, update the guard): $1"
  elif [ "$(rules "$T/m.nix")" = "$WANT" ]; then fail=$((fail+1)); echo "  FAIL mutation not caught: $1"; else pass=$((pass+1)); echo "  ok   mutation caught: $1"; fi
}
mut "role filter removed (clients/hub would join)" 's/ *&& (v.role or null) == "spoke"//'
mut "wg0-only guard removed (wg-public would mesh)" 's/lib.optionalAttrs (meshKey == "wireguard" && directSpokePeersEnabled)/lib.optionalAttrs directSpokePeersEnabled/'
mut "switch gate removed (direct peers unconditional again, as in 3eea40f)" 's/lib.optionalAttrs (meshKey == "wireguard" && directSpokePeersEnabled)/lib.optionalAttrs (meshKey == "wireguard")/'
mut "switch default flipped to on when absent" 's/cloudData.mesh.direct_spoke_peers or false/cloudData.mesh.direct_spoke_peers or true/'
mut "switch reads another field" 's/cloudData.mesh.direct_spoke_peers or false/cloudData.mesh.port or false/'
mut "hub peer dropped from the spoke config" 's/ *+ mkPeer hubName hub$//'
mut "direct peers not wired into the spoke config" 's/ *+ lib.concatStrings (lib.mapAttrsToList mkPeer (directSpokePeers name))//'

# Real evaluation of the module (pure eval, no build), when the tools are there: the generated wg0 template of
# every spoke, switch absent / false / true. Compares peer names and AllowedIPs only; no key is printed.
NP="${WG_GUARD_NIXPKGS:-}"
if command -v nix-instantiate >/dev/null 2>&1 && [ -n "$NP" ] && [ -f "$NP/lib/default.nix" ]; then
  evalpeers() { # mode -> same line format as model()
    local d="$T/ev-$1" vm out
    mkdir -p "$d/network"; cp "$NIX" "$d/network/wireguard.nix"
    python3 -I - "$DATA" "$1" > "$d/_cloud-data-consolidated.json" <<'PY'
import sys, json
j = json.load(open(sys.argv[1])); w = j["native"]["wireguard"]
if sys.argv[2] == "absent": w.pop("direct_spoke_peers", None)
else: w["direct_spoke_peers"] = sys.argv[2] == "true"
json.dump(j, sys.stdout)
PY
    for vm in $(printf '%s\n' "$HUBONLY" | cut -d: -f1); do
      out=$(nix-instantiate --eval --strict --json -E "let lib = (import $NP/lib) // { hm = { dag = { entryAfter = _: s: s; }; }; }; m = (import $d/network/wireguard.nix { vmName = \"$vm\"; }) { config = {}; inherit lib; pkgs = {}; }; in m.home.activation.wireguard_wg0" 2>/dev/null) || { echo "$vm: EVAL FAILED"; continue; }
      printf '%s' "$out" | python3 -I -c '
import sys, json, re
vm = sys.argv[1]; t = json.load(sys.stdin)
blocks = re.findall(r"\[Peer\]\s*\n\s*# (\S+)\n(?:.*\n)*?\s*AllowedIPs = ([^,\n]+)", t)
print("%s: %s" % (vm, " ".join("%s=%s" % b for b in blocks)))' "$vm"
    done
  }
  ck "nix eval, switch absent: every spoke's generated wg0 config has exactly the hub peer" "$(evalpeers absent)" "$HUBONLY"
  ck "nix eval, switch false: every spoke's generated wg0 config has exactly the hub peer" "$(evalpeers false)" "$HUBONLY"
  ck "nix eval, switch true: hub peer plus a /32 for each other spoke" "$(evalpeers true)" "$ONPAIRS"
else
  echo "  note nix eval of the real module skipped (needs nix-instantiate and WG_GUARD_NIXPKGS=<nixpkgs source>); the static rules and the model above ran"
fi
echo "  passed $pass, failed $fail"
[ "$pass" -gt 0 ] && [ "$fail" -eq 0 ]
