#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/wg-public-hub-wg0-bridge.test.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2124: a phone still on the old v4-split profile answers only sources inside the wg-public subnet (its wg0 hub peer
# is the dead gcp-proxy), yet the router dials it at its wg0 address (10.0.0.10, fd0c:1d00::10) from oci-apps over
# wg0. The wg-public hub therefore source-NATs wg0-subnet traffic leaving through wg-public, v4 and v6, so the reply
# comes back to the hub. Static guard on the firewall module source (no nix needed): the rules exist, are gated on the
# wg-public hub role, are scoped to the wg-public egress interface only, and come out of the declared subnets (no
# literal address). Each mutation of a copy turns it red.
# Usage: bash 9_others/test/wg-public-hub-wg0-bridge.test.sh
set -eu
ROOT="$(cd "$(dirname "$0")" && pwd)"
while [ ! -d "$ROOT/b_infra/_shared/vm-pilot/src/modules/network" ] && [ "$ROOT" != "/" ]; do ROOT="$(dirname "$ROOT")"; done
FW="$ROOT/b_infra/_shared/vm-pilot/src/modules/network/firewall.nix"
[ -f "$FW" ] || { echo "::error::$FW not found - this guard is unrun, not passing"; exit 1; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
fail=0
check() { # file label
  f="$1"; l="$2"
  grep -q 'optionalString (isWgPublicHub && wgPublicSubnet != null)' "$f" || { echo "FAIL $l: v4 bridge not gated on the wg-public hub"; return 1; }
  grep -q 'iptables -t nat -A POSTROUTING -s ${wgSubnet} -o wg-public -j MASQUERADE' "$f" || { echo "FAIL $l: v4 wg0->wg-public MASQUERADE missing"; return 1; }
  grep -q 'optionalString (isWgPublicHub && wgSubnetV6 != null)' "$f" || { echo "FAIL $l: v6 bridge not gated on the wg-public hub"; return 1; }
  grep -q 'ip6tables -t nat -A POSTROUTING -s ${wgSubnetV6} -o wg-public -j MASQUERADE' "$f" || { echo "FAIL $l: v6 wg0->wg-public MASQUERADE missing"; return 1; }
  if grep -nE 'POSTROUTING.*-o wg-public' "$f" | grep -qE '10\.0\.0\.|fd0c:'; then echo "FAIL $l: literal address in the bridge rule"; return 1; fi
  return 0
}
if check "$FW" real; then echo "  ok    real module carries the wg0->wg-public bridge"; else fail=1; fi
mut() { # name sed-expr
  cp "$FW" "$TMP/m.nix"; sed -i "$2" "$TMP/m.nix"
  if check "$TMP/m.nix" "mut-$1" >/dev/null; then echo "FAIL  mutation $1 not caught"; fail=1; else echo "  ok    mutation $1 caught"; fi
}
mut v4 's/-s ${wgSubnet} -o wg-public -j MASQUERADE/-s ${wgSubnet} -o ens3 -j MASQUERADE/'
mut v6 's/-s ${wgSubnetV6} -o wg-public -j MASQUERADE/-s fd0c:1d00::\/64 -o wg-public -j MASQUERADE/'
mut gate 's/isWgPublicHub \&\& wgPublicSubnet != null/isWgPublicPeer \&\& wgPublicSubnet != null/'
exit $fail
