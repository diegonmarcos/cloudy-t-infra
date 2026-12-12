#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_hub_ipv6_nat64_2052.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2052: the wg-public hub (oci-analytics) must hold its public IPv6 and run its NAT64 translator, or every IPv6 path
# through it is dead: the phone's pinned v6 relay address (vpn AAAA ...:6eee), the v6 profiles' endpoint, the v4-full
# profile's ::/0 egress and the NAT64 /96 all end at this host. Found on 2026-12-05:
#  1. nat64-tayga.service had failed 90111 times: its ExecStartPost carried shell syntax ("2>/dev/null || true") that
#     systemd passes to ip as arguments, ip exited 255 and the unit never came up.
#  2. ens3 had no global IPv6 although 99-ipv6.yaml (and networkd's rendered file) declared the /128, and ipv6-guest's
#     activation skipped everything while the drop-in text was unchanged, so no deploy ever put it back.
# Static guard (no nix needed): the rules below hold on the module sources, and each mutation of a copy turns it red.
# Usage: bash 9_others/test/test_hub_ipv6_nat64_2052.sh
set -eu
ROOT="$(cd "$(dirname "$0")" && pwd)"
while [ ! -d "$ROOT/b_infra/_shared/vm-pilot/src/modules/network" ] && [ "$ROOT" != "/" ]; do ROOT="$(dirname "$ROOT")"; done
NET="$ROOT/b_infra/_shared/vm-pilot/src/modules/network"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
pass=0; fail=0
ok() { pass=$((pass+1)); echo "  ok   $1"; }
bad() { fail=$((fail+1)); echo "  FAIL $1"; }

# rules <nat64.nix> <ipv6-guest.nix>: one token per rule that holds.
rules() { python3 -I - "$1" "$2" <<'PY'
import re, sys
nat, guest = (open(p).read() for p in sys.argv[1:3])
out = []
# systemd Exec lines run without a shell: a line that is not "/bin/sh -c" must carry no redirection or || / &&.
execs = re.findall(r'^\s*(Exec(?:Start|StartPre|StartPost|Stop|StopPost|Reload)=.*)$', nat, re.M)
bare = [e for e in execs if "/bin/sh -c" not in e]
if execs and not [e for e in bare if re.search(r'2>|>/dev/null|\|\||&&', e)]: out.append("no-shell-syntax-in-bare-exec")
if re.search(r'ExecStartPost=-\$\{pkgs\.iproute2\}/bin/ip route replace \$\{nat64Prefix\} dev \$\{tunDevice\}', nat): out.append("nat64-route-idempotent")
if re.search(r'ExecStartPost=-\$\{pkgs\.iproute2\}/bin/ip route replace \$\{xlatePool\} dev \$\{tunDevice\}', nat): out.append("pool-route-idempotent")
if re.search(r'systemctl is-active --quiet nat64-tayga\.service', nat) and re.search(r'systemctl restart --no-block nat64-tayga\.service', nat): out.append("inactive-unit-restarted")
if re.search(r'ip -6 addr replace \$\{analyticsIpv6Cidr\} dev "\$IFACE"', guest) and re.search(r'grep -qF "\$\{analyticsIpv6\}/"', guest): out.append("address-reasserted")
if not re.search(r'ip -6 route (add|replace|del)', guest): out.append("no-route-touched")
print(" ".join(out))
PY
}
WANT="no-shell-syntax-in-bare-exec nat64-route-idempotent pool-route-idempotent inactive-unit-restarted address-reasserted no-route-touched"
got="$(rules "$NET/nat64-tayga.nix" "$NET/ipv6-guest.nix")"
[ "$got" = "$WANT" ] && ok "real modules: $WANT" || bad "real modules: want '$WANT', got '$got'"

# mutations: each must drop exactly its token
mut() { # name, file(nat|guest), python replacement (s -> s), token
  cp "$NET/nat64-tayga.nix" "$TMP/nat.nix"; cp "$NET/ipv6-guest.nix" "$TMP/guest.nix"
  python3 -I - "$TMP/$2.nix" "$3" <<'PY'
import sys
p, code = sys.argv[1:3]
s = open(p).read(); n = eval(code, {"s": s})
assert n != s, "mutation changed nothing"
open(p, "w").write(n)
PY
  g="$(rules "$TMP/nat.nix" "$TMP/guest.nix")"
  case " $g " in *" $4 "*) bad "mutation '$1' was not caught ($4 still holds)";; *) ok "mutation RED: $1";; esac
}
mut "the 90111-restart line back" nat 's.replace("ExecStartPost=-${pkgs.iproute2}/bin/ip route replace ${nat64Prefix} dev ${tunDevice}", "ExecStartPost=${pkgs.iproute2}/bin/ip route add ${nat64Prefix} dev ${tunDevice} 2>/dev/null || true")' no-shell-syntax-in-bare-exec
mut "nat64 route not idempotent" nat 's.replace("ip route replace ${nat64Prefix}", "ip route add ${nat64Prefix}")' nat64-route-idempotent
mut "pool route failure fails the unit" nat 's.replace("ExecStartPost=-${pkgs.iproute2}/bin/ip route replace ${xlatePool}", "ExecStartPost=${pkgs.iproute2}/bin/ip route replace ${xlatePool}")' pool-route-idempotent
mut "unchanged config skips a dead unit" nat 's.replace("systemctl restart --no-block nat64-tayga.service", "true")' inactive-unit-restarted
mut "missing address not re-asserted" guest 's.replace("ip -6 addr replace ${analyticsIpv6Cidr}", "ip -6 addr show ${analyticsIpv6Cidr}")' address-reasserted
mut "guest module touches a route" guest 's.replace("ip -6 addr replace ${analyticsIpv6Cidr}", "ip -6 route replace default dev \"$IFACE\"; ip -6 addr replace ${analyticsIpv6Cidr}")' no-route-touched

echo "hub ipv6/nat64 guard: $pass ok, $fail failed"
[ "$fail" -eq 0 ]
