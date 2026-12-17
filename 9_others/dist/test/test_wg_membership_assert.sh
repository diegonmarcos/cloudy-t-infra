#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_wg_membership_assert.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2166: vm-pilot wireguard.nix renders a peer only if mesh.json declares it with class hub|vm|device and status active|standby,
# and its activation syncs live on EVERY run and FAILS the deploy (exit 77 -> exit 1) when syncconf fails.
# Evaluates the real module with nixpkgs lib for every VM and mesh, then mutates a COPY of the module data:
#   a retired entry, an unknown entry, a class outside hub/vm/device, and a consolidated file without mesh_peers must each
#   fail the evaluation. Static rules on the activation text: syncconf outside the "config changed" branch, strict failure.
# Needs nix-instantiate and the nixpkgs flake; without them it says so and exits 0 (CI lint installs nix).
set -u
ROOT="$(cd "$(dirname "$0")" && pwd)"
while [ ! -d "$ROOT/b_infra/_shared/vm-pilot" ] && [ "$ROOT" != "/" ]; do ROOT="$(dirname "$ROOT")"; done
MOD="$ROOT/b_infra/_shared/vm-pilot/src/modules"
pass=0; fail=0
ck() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "  ok   $1"; else fail=$((fail+1)); echo "  FAIL $1 (want '$3', got '$2')"; fi; }
SRC="$MOD/network/wireguard.nix"
# static rules (no nix needed)
ck "syncconf is not inside the changed-config branch only" "$(python3 -I - "$SRC" <<'PY'
import re, sys
s = open(sys.argv[1]).read()
i = s.index('if [ "$NEW_CONF" = "$CURRENT" ]'); j = s.index('syncconf ${interfaceName}')
seg = s[i:j]
# the first fi after the compare closes it before the active-interface check that holds syncconf
print("every-run" if re.search(r'\n    fi\n    if \$SUDO systemctl is-active', seg) else "only-on-change")
PY
)" every-run
ck "a failed syncconf exits 77 and the activation fails" "$(grep -Ec '^ +exit 77$' "$SRC")$(grep -c '_wg_rc:-0}" -eq 77' "$SRC")" 11
ck "the failure is not swallowed with '|| echo' on syncconf" "$(grep -c 'syncconf failed — interface left up' "$SRC")" 0
ck "alert on a failed syncconf at priority 5" "$(grep -c 'wg syncconf failed' "$SRC")" 1
if ! command -v nix-instantiate >/dev/null || ! timeout 120 nix-instantiate --eval --expr '(builtins.getFlake "nixpkgs").lib.version' >/dev/null 2>&1; then
  echo "  note nix or the nixpkgs flake is unavailable here: the evaluation checks were skipped"; echo "wg-membership: passed $pass, failed $fail"; [ "$fail" -eq 0 ]; exit
fi
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
cat > "$W/eval.nix" <<'N'
{ root, vm, mesh ? "wg0" }:
let
  lib = (builtins.getFlake "nixpkgs").lib // { hm.dag.entryAfter = _: s: s; };
  m = import (root + "/network/wireguard.nix") ({ vmName = vm; } // (if mesh == "wg0" then {} else { interfaceName = "wg-public"; meshKey = "wireguard_public"; secretEnvName = "WG_PUBLIC_PRIVATE_KEY"; }));
  r = m { config = {}; inherit lib; pkgs = {}; };
in builtins.seq (builtins.deepSeq r.home.sessionVariables null) r.home.activation.${if mesh == "wg0" then "wireguard_wg0" else "wireguard_wg_public"}
N
ev() { nix-instantiate --eval --strict --expr "import $W/eval.nix { root = \"$1\"; vm = \"$2\"; mesh = \"$3\"; }" 2>&1; }
mk() { rm -rf "$W/$1"; mkdir -p "$W/$1/network"; cp "$MOD/network/wireguard.nix" "$W/$1/network/"; cp -L "$MOD/_cloud-data-consolidated.json" "$W/$1/_cloud-data-consolidated.json"; }
mk real
for v in oci-analytics oci-apps oci-mail; do for m in wg0 wg-public; do
  out=$(ev "$W/real" $v $m); case "$out" in \"*) r=renders;; *) r="error: $(echo "$out" | head -2)";; esac
  ck "$v $m renders with the real declaration" "$r" renders
done; done
out=$(ev "$W/real" gcp-proxy wg0); case "$out" in \"*) r=renders;; *) r="error: $(echo "$out" | head -2)";; esac
ck "gcp-proxy (standby, no wg0 address) still evaluates" "$r" renders
mutate() { # name, python body on c (the consolidated json), expected error fragment
  mk m; python3 -I - "$W/m/_cloud-data-consolidated.json" "$2" <<'PY'
import json, sys
f, body = sys.argv[1], sys.argv[2]
c = json.load(open(f)); exec(body.replace("\\n", "\n"), {"c": c}); json.dump(c, open(f, "w"))
PY
  out=$(ev "$W/m" oci-analytics wg0); case "$out" in *"$3"*) ck "refused: $1" yes yes;; *) ck "refused: $1" "$(echo "$out" | head -c 160)" yes;; esac
}
mutate "retired entry still rendered"   'for p in c["native"]["mesh_peers"]["peers"]:\n    if p["id"] == "samsung-a37": p["status"] = "retired"' "only active or standby"
mutate "entry not in mesh.json"         'c["native"]["wireguard"]["clients"]["intruder"] = {"wg_ip": "10.0.0.99", "wg_ipv6": "fd0c:1d00::99", "role": "client", "wg_public_key": "A"*43 + "="}' "not declared in mesh.json"
mutate "class outside hub/vm/device"    'for p in c["native"]["mesh_peers"]["peers"]:\n    if p["id"] == "termux": p["class"] = "service"' "only hub, vm or device"
mutate "no mesh_peers in the data"      'del c["native"]["mesh_peers"]' "mesh_peers is missing"
echo "wg-membership: passed $pass, failed $fail"; [ "$fail" -eq 0 ]
