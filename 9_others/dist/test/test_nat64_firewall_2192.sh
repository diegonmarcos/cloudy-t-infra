#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_nat64_firewall_2192.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2192: NAT64 egress on the wg-public hub (oci-analytics) was dead while every unit reported healthy.
# firewall.nix flushes every table on each run (it is the single owner of the rules), and the NAT64
# pool MASQUERADE plus the nat64 tun FORWARD accepts were added only by the tayga unit's ExecStartPost,
# so the first firewall run after a tayga start deleted them (live 2026-12-22: tayga active since
# 12-05, no 192.168.255.0/24 MASQUERADE, no nat64 FORWARD rule). Rules guarded here:
#  1. firewall.nix emits the pool MASQUERADE and the v4 + v6 nat64 FORWARD accepts under nat64Enabled;
#  2. firewall.nix and nat64-tayga.nix agree on the gate VM, the pool and the tun device;
#  3. the tayga unit carries no bare "\$" systemd escape (it hands sh "\\$$5" instead).
# Each rule is proven by a mutation of a copy. With nix available the rendered scripts are checked too.
# Usage: bash 9_others/test/test_nat64_firewall_2192.sh
set -eu
ROOT="$(cd "$(dirname "$0")" && pwd)"
while [ ! -d "$ROOT/b_infra/_shared/vm-pilot/src/modules/network" ] && [ "$ROOT" != "/" ]; do ROOT="$(dirname "$ROOT")"; done
NET="$ROOT/b_infra/_shared/vm-pilot/src/modules/network"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
pass=0; fail=0
ok() { pass=$((pass+1)); echo "  ok   $1"; }
bad() { fail=$((fail+1)); echo "  FAIL $1"; }

rules() { python3 -I - "$1" "$2" <<'PY'
import re, sys
fw, nat = (open(p).read() for p in sys.argv[1:3])
out = []
def blocks(src):
    return re.findall(r"\$\{lib\.optionalString nat64Enabled ''(.*?)''\}", src, re.S)
b = blocks(fw)
if any(re.search(r'iptables -t nat -A POSTROUTING -s \$\{nat64Pool\} -o "\$EGRESS_IF" -j MASQUERADE', x) for x in b): out.append("pool-masquerade")
if any(re.search(r'^\s*iptables -A FORWARD -i \$\{nat64Tun\} -j ACCEPT', x, re.M) and re.search(r'^\s*iptables -A FORWARD -o \$\{nat64Tun\} -j ACCEPT', x, re.M) for x in b): out.append("v4-forward")
if any(re.search(r'ip6tables -A FORWARD -i \$\{nat64Tun\} -j ACCEPT', x) and re.search(r'ip6tables -A FORWARD -o \$\{nat64Tun\} -j ACCEPT', x) for x in b): out.append("v6-forward")
g = lambda pat, s: (re.search(pat, s) or [None, None])[1]
same = (g(r'nat64Enabled = vmName == "([^"]+)"', fw) == g(r'enabled = vmName == "([^"]+)"', nat) is not None
        and g(r'nat64Pool = "([^"]+)"', fw) == g(r'xlatePool\s*= "([^"]+)"', nat) is not None
        and g(r'nat64Tun = "([^"]+)"', fw) == g(r'tunDevice\s*= "([^"]+)"', nat) is not None)
if same: out.append("modules-agree")
unit = re.search(r"taygaUnit = ''(.*?)\n  '';", nat, re.S)
if unit and not [l for l in unit.group(1).splitlines() if not l.lstrip().startswith('#') and re.search(r'(?<!\\)\\\$', l)]: out.append("no-bare-escape")
print(" ".join(out))
PY
}
WANT="pool-masquerade v4-forward v6-forward modules-agree no-bare-escape"
got="$(rules "$NET/firewall.nix" "$NET/nat64-tayga.nix")"
[ "$got" = "$WANT" ] && ok "real modules: $WANT" || bad "real modules: want '$WANT', got '$got'"

mut() { # name, file(fw|nat), python expression on s, token that must disappear
  cp "$NET/firewall.nix" "$TMP/fw.nix"; cp "$NET/nat64-tayga.nix" "$TMP/nat.nix"
  python3 -I - "$TMP/$2.nix" "$3" <<'PY'
import sys
p, code = sys.argv[1:3]
s = open(p).read(); n = eval(code, {"s": s})
assert n != s, "mutation changed nothing"
open(p, "w").write(n)
PY
  g="$(rules "$TMP/fw.nix" "$TMP/nat.nix")"
  case " $g " in *" $4 "*) bad "mutation '$1' was not caught ($4 still holds)";; *) ok "mutation RED: $1";; esac
}
mut "pool MASQUERADE dropped from the firewall" fw 's.replace("iptables -t nat -A POSTROUTING -s ${nat64Pool} -o \"$EGRESS_IF\" -j MASQUERADE", "true")' pool-masquerade
mut "v4 tun FORWARD dropped" fw 's.replace("    iptables -A FORWARD -o ${nat64Tun} -j ACCEPT\n", "")' v4-forward
mut "v6 tun FORWARD dropped" fw 's.replace("      ip6tables -A FORWARD -o ${nat64Tun} -j ACCEPT\n", "")' v6-forward
mut "tayga moves to another VM" nat 's.replace("enabled = vmName == \"oci-analytics\"", "enabled = vmName == \"oci-apps\"")' modules-agree
mut "pool renumbered in tayga only" nat 's.replace("xlatePool  = \"192.168.255.0/24\"", "xlatePool  = \"192.168.254.0/24\"")' modules-agree
mut "bare backslash-dollar escape back in the unit" nat 's.replace("{print \\\\$$5; exit}", "{print \\$$5; exit}")' no-bare-escape

# Rendered check (nix): the oci-analytics script carries the rules, oci-apps carries none.
if command -v nix-instantiate >/dev/null 2>&1 && nix-instantiate --eval -E '(import <nixpkgs> {}).lib.version' >/dev/null 2>&1; then
  r() { nix-instantiate --eval --strict --json -E "
    let lib = (import <nixpkgs> {}).lib // { hm.dag.entryAfter = _: x: x; }; pkgs = import <nixpkgs> {};
        m = import $NET/firewall.nix { vmName = \"$1\"; } { config = {}; inherit lib pkgs; };
    in m.home.file.\".local/share/firewall/firewall.sh\".text" | python3 -c 'import json,sys; print(json.load(sys.stdin))'; }
  a="$(r oci-analytics)"; o="$(r oci-apps)"
  echo "$a" | grep -q 'iptables -t nat -A POSTROUTING -s 192.168.255.0/24 -o "$EGRESS_IF" -j MASQUERADE' && echo "$a" | grep -q 'ip6tables -A FORWARD -o nat64 -j ACCEPT' \
    && ok "eval: oci-analytics renders the NAT64 rules" || bad "eval: oci-analytics lacks the NAT64 rules"
  echo "$o" | grep -q 'nat64\|192.168.255' && bad "eval: oci-apps renders NAT64 rules" || ok "eval: oci-apps renders none"
fi

echo "nat64 firewall guard: $pass ok, $fail failed"
[ "$fail" -eq 0 ]
