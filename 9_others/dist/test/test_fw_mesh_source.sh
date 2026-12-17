#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_fw_mesh_source.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2166: firewall.nix must not accept a mesh SOURCE address on a non-wg interface. The old rule
# `iptables -A INPUT -s <wg-public subnet> -j ACCEPT` was bound to no interface (a spoofed 10.1.0.x on eth0 passed), and
# ip6tables had the same for both ULA subnets. Now: the wg interfaces are accepted, then every mesh subnet is DROPPED, both
# BEFORE the first port rule. Evaluates the real module (nixpkgs lib) for every VM and checks the rendered script order.
# Mutations: an unbound ACCEPT, or the DROP after the SSH rule, must be refused. Needs nix + the nixpkgs flake (else skipped, said so).
set -u
ROOT="$(cd "$(dirname "$0")" && pwd)"
while [ ! -d "$ROOT/b_infra/_shared/vm-pilot" ] && [ "$ROOT" != "/" ]; do ROOT="$(dirname "$ROOT")"; done
MOD="$ROOT/b_infra/_shared/vm-pilot/src/modules"
pass=0; fail=0
ck() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "  ok   $1"; else fail=$((fail+1)); echo "  FAIL $1 (want '$3', got '$2')"; fi; }
if ! command -v nix-instantiate >/dev/null || ! timeout 120 nix-instantiate --eval --expr '(builtins.getFlake "nixpkgs").lib.version' >/dev/null 2>&1; then
  echo "  note nix or the nixpkgs flake is unavailable here: skipped"; echo "fw-mesh-source: passed 0, failed 0 (skipped)"; exit 0; fi
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
# a private copy of the two modules next to the generated consolidated data (the in-tree data is a symlink chain)
MOD0="$MOD"; MOD="$W/mod"; mkdir -p "$MOD/network" "$MOD/security"
cp "$MOD0/network/firewall.nix" "$MOD/network/"; cp "$MOD0/security/sshd-hardening.nix" "$MOD/security/"
cp "$ROOT/1_cloud-configs/dist/_cloud-data-consolidated.json" "$MOD/_cloud-data-consolidated.json"
cat > "$W/eval.nix" <<'N'
{ root, vm }:
let
  pk = builtins.getFlake "nixpkgs";
  lib = pk.lib // { hm.dag.entryAfter = _: s: s; };
  m = import (root + "/network/firewall.nix") { vmName = vm; publicPorts = []; };
  r = m { config = {}; inherit lib; pkgs = { iptables = "/iptables"; }; };
in r.home.file.".local/share/firewall/firewall.sh".text
N
unjson() { python3 -I -c 'import sys,json; t=sys.stdin.read()
try: print(json.loads(t), end="")
except Exception: print(t, end="")'; }
render() { nix-instantiate --eval --strict --json --expr "import $W/eval.nix { root = \"$1\"; vm = \"$2\"; }" 2>&1 | unjson; }
check() { # check <script file> -> prints "ok" or reasons
python3 -I - "$1" <<'PY'
import re, sys
t = open(sys.argv[1]).read().splitlines()
def idx(pat, start=0):
    for i in range(start, len(t)):
        if re.search(pat, t[i]): return i
    return -1
p = []
if not t or not t[0].startswith("#!/bin/bash"): p.append("render failed: " + (t[0][:160] if t else "empty"))
if idx(r'-A INPUT -s \S+ -j ACCEPT') != -1 or idx(r'ip6tables -A INPUT -s \S+ -j ACCEPT') != -1: p.append("an unbound `-s <subnet> -j ACCEPT` exists")
v4 = idx(r'^\s*iptables -A INPUT -s 10\.0\.0\.0/24 .*-j DROP'); ssh = idx(r'^\s*iptables -A INPUT -p tcp --dport 22')
w0 = idx(r'^\s*iptables -A INPUT -i wg0 -j ACCEPT')
if v4 == -1: p.append("no v4 DROP for the wg0 subnet")
elif not (w0 != -1 and w0 < v4 < ssh): p.append("v4 order: wg0 accept < drop < ssh port rule violated")
v6 = idx(r'^\s*ip6tables -A INPUT -s fd0c:1d00::/64 -j DROP'); ssh6 = idx(r'^\s*ip6tables -A INPUT -p tcp --dport 22')
w06 = idx(r'^\s*ip6tables -A INPUT -i wg0 -j ACCEPT')
if v6 == -1: p.append("no v6 DROP for the wg0 ULA")
elif not (w06 != -1 and w06 < v6 < ssh6): p.append("v6 order violated")
print("; ".join(p) or "ok")
PY
}
for v in oci-analytics oci-apps oci-mail; do
  render "$MOD" "$v" > "$W/$v.sh"
  ck "$v: mesh sources dropped off the wg interfaces, before any port rule" "$(check "$W/$v.sh")" ok
  case $v in oci-analytics|oci-apps|oci-mail) ck "$v: the wg-public subnet is dropped too" "$(grep -c 'iptables -A INPUT -s 10.1.0.0/24 .*-j DROP' "$W/$v.sh")" 1;; esac
done
sed 's#iptables -A INPUT -s 10.0.0.0/24 -m comment --comment "mesh source off a wg interface" -j DROP#iptables -A INPUT -s 10.0.0.0/24 -j ACCEPT#' "$W/oci-mail.sh" > "$W/m1.sh"
ck "mutation: an unbound ACCEPT is refused" "$(check "$W/m1.sh" | grep -c unbound)" 1
python3 -I - "$W/oci-mail.sh" "$W/m2.sh" <<'PY'
import sys
t = open(sys.argv[1]).read().splitlines()
d = [i for i, l in enumerate(t) if 'mesh source off a wg interface' in l][0]
line = t.pop(d)
s = [i for i, l in enumerate(t) if l.strip().startswith('iptables -A INPUT -p tcp --dport 22')][0]
t.insert(s + 1, line)
open(sys.argv[2], 'w').write("\n".join(t))
PY
ck "mutation: the DROP after the SSH rule is refused" "$(check "$W/m2.sh" | grep -c order)" 1
# ── the second INPUT writer: security/sshd-hardening.nix (ssh-firewall.sh re-flushes INPUT ~5 s after firewall.sh, so it
#    is the chain that is LIVE). Same rule: wg interface accepted, mesh sources dropped, both before any port rule.
cat > "$W/evalssh.nix" <<'N'
{ root, vm }:
let
  pk = builtins.getFlake "nixpkgs";
  lib = pk.lib // { hm.dag.entryAfter = _: s: s; };
  m = import (root + "/security/sshd-hardening.nix") { vmName = vm; };
  r = m { config = {}; inherit lib; pkgs = {}; };
in r.home.activation.sshdHardening
N
rendssh() { nix-instantiate --eval --strict --json --expr "import $W/evalssh.nix { root = \"$1\"; vm = \"$2\"; }" 2>&1 | unjson | sed -n '/^#!\/bin\/bash/,/^FWEOF/p'; }
sshcheck() {
python3 -I - "$1" <<'PY'
import re, sys
t = open(sys.argv[1]).read().splitlines()
def idx(pat, start=0):
    for i in range(start, len(t)):
        if re.search(pat, t[i]): return i
    return -1
p = []
if not t or not t[0].startswith("#!/bin/bash"): p.append("render failed: " + (t[0][:160] if t else "empty"))
if idx(r'iptables -A INPUT -s \S+ -j ACCEPT') != -1: p.append("an unbound `-s <subnet> -j ACCEPT` is live in ssh-firewall.sh")
w0 = idx(r'^iptables -A INPUT -i wg0 -j ACCEPT'); d = idx(r'^iptables -A INPUT -s 10\.0\.0\.0/24 .*-j DROP'); port = idx(r'--dport')
if not (w0 != -1 and d != -1 and w0 < d < port): p.append("order wg0 accept < mesh DROP < first port rule violated")
print("; ".join(p) or "ok")
PY
}
for v in oci-analytics oci-apps oci-mail; do
  rendssh "$MOD" "$v" > "$W/ssh-$v.sh"
  ck "$v: ssh-firewall.sh (the live INPUT chain) binds mesh trust to the wg interfaces" "$(sshcheck "$W/ssh-$v.sh")" ok
  ck "$v: ssh-firewall.sh drops the wg-public subnet off the wg interface" "$(grep -c 'iptables -A INPUT -s 10.1.0.0/24 .*-j DROP' "$W/ssh-$v.sh")" 1
done
sed 's#-s 10.0.0.0/24 -m comment --comment "mesh source off a wg interface" -j DROP#-s 10.0.0.0/24 -j ACCEPT#' "$W/ssh-oci-mail.sh" > "$W/m3.sh"
ck "mutation: an unbound ACCEPT in ssh-firewall.sh is refused" "$(sshcheck "$W/m3.sh" | grep -c unbound)" 1
echo "fw-mesh-source: passed $pass, failed $fail"; [ "$fail" -eq 0 ]
