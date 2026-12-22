#!/bin/sh

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_conntrack_max_2191.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2191: services-server (oci-analytics, 1 GB, wg-public hub + NAT64) ran the kernel default
# nf_conntrack_max = 7680 and dropped packets 635 times in 24 h ("nf_conntrack: table full").
# resource-bouncer.nix declares a tiered ceiling and loads nf_conntrack through modules-load.d so the
# key exists when systemd-sysctl applies it at boot. Evaluated with nix when available.
set -u
ROOT="$(cd "$(dirname "$0")" && pwd)"
while [ ! -d "$ROOT/b_infra/_shared/vm-pilot/src/modules/protection" ] && [ "$ROOT" != "/" ]; do ROOT="$(dirname "$ROOT")"; done
D="$ROOT/b_infra/_shared/vm-pilot/src/modules/protection"
fail=0; ok(){ echo "  ok   $1"; }; bad(){ echo "  FAIL $1"; fail=1; }
check() { # file -> tokens
  f="$1"; t=""
  grep -q 'conntrackMax = if safeRamMB <= 2048 then 32768 else 131072;' "$f" && t="$t tier"
  grep -q '^    net.netfilter.nf_conntrack_max = ${toString conntrackMax}$' "$f" && t="$t key"
  grep -q 'echo nf_conntrack | $SUDO tee /etc/modules-load.d/99-system-protection-conntrack.conf' "$f" && t="$t boot"
  echo "$t"
}
got="$(check "$D/resource-bouncer.nix")"
[ "$got" = " tier key boot" ] && ok "declared: ceiling tiers, sysctl key, boot module load" || bad "declared: got '$got'"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
mut() { # name, sed expression, token that must disappear
  sed "$2" "$D/resource-bouncer.nix" > "$TMP/rb.nix"
  cmp -s "$TMP/rb.nix" "$D/resource-bouncer.nix" && { bad "mutation '$1' changed nothing"; return; }
  case " $(check "$TMP/rb.nix") " in *" $3 "*) bad "mutation '$1' not caught";; *) ok "mutation RED: $1";; esac
}
mut "ceiling back to the kernel default" 's/then 32768 else 131072/then 7680 else 7680/' tier
mut "sysctl key dropped" '/net.netfilter.nf_conntrack_max = /d' key
mut "module not loaded at boot" '/modules-load.d\/99-system-protection-conntrack.conf/d' boot
if command -v nix-instantiate >/dev/null 2>&1 && nix-instantiate --eval -E '(import <nixpkgs> {}).lib.version' >/dev/null 2>&1; then
  r() { nix-instantiate --eval --strict --json -E "
    let lib = (import <nixpkgs> {}).lib // { hm.dag.entryAfter = _: x: x; };
        m = import $D/resource-bouncer.nix { config = {}; pkgs = { e2fsprogs = null; }; inherit lib; ramMB = $1; vmName = \"oci-analytics\"; };
    in m.home.file.\".local/share/system-protection/sysctl.conf\".text" | python3 -c 'import json,sys; print(json.load(sys.stdin))'; }
  r 1024 | grep -q '^net.netfilter.nf_conntrack_max = 32768$' && ok "eval: 1 GB box 32768" || bad "eval: 1 GB box not 32768"
  r 24576 | grep -q '^net.netfilter.nf_conntrack_max = 131072$' && ok "eval: 24 GB box 131072" || bad "eval: 24 GB box not 131072"
fi
[ "$fail" -eq 0 ] && echo PASS || { echo FAIL; exit 1; }
