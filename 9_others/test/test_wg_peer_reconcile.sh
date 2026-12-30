#!/usr/bin/env bash
# #2166: the per-VM peer reconciler (vm-pilot scripts/wg-peer-reconcile.sh), run against a fake `wg`.
# Proves: report mode removes nothing; enforce removes undeclared with NO count cap (4 junk peers); AllowedIPs are
# compared per key; a tampered or missing declared list fails the integrity check and touches nothing; every run with a
# finding alerts at priority 5 with no de-duplication; a clean run is silent; report.json is written.
set -eu
ROOT="$(cd "$(dirname "$0")" && pwd)"
while [ ! -d "$ROOT/b_infra/_shared/vm-pilot" ] && [ "$ROOT" != "/" ]; do ROOT="$(dirname "$ROOT")"; done
S="$ROOT/b_infra/_shared/vm-pilot/src/modules/scripts/wg-peer-reconcile.sh"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
pass=0; fail=0
ck() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "  ok   $1"; else fail=$((fail+1)); echo "  FAIL $1 (want '$3', got '$2')"; fi; }
K() { printf '%s%s=' "$1" "$(printf 'A%.0s' $(seq 1 $((43-${#1}))))"; }
A=$(K a); B=$(K b); C=$(K c); J1=$(K j1); J2=$(K j2); J3=$(K j3); J4=$(K j4)
# fake wg: state file "key ips" lines; `wg show <if> peers|allowed-ips|interfaces`, `wg set <if> peer <k> remove`
cat > "$W/wg" <<'F'
#!/bin/sh
ST="$FAKE_STATE"
case "$1 $3" in
  "show peers") cut -d' ' -f1 "$ST" ;;
  "show allowed-ips") awk '{printf "%s\t%s\n",$1,$2}' "$ST" | sed 's/,/ /g' ;;
  "set peer") grep -v "^$4 " "$ST" > "$ST.n"; mv "$ST.n" "$ST" ;;
esac
[ "$1" = show ] && [ "$2" = interfaces ] && echo wg0
exit 0
F
chmod +x "$W/wg"
decl() { # decl <dir> <lines...>: writes declared + meta
  mkdir -p "$1"; : > "$1/wg0.declared"; shift_dir="$1"; shift
  for l in "$@"; do printf '%s\n' "$l" >> "$shift_dir/wg0.declared"; done
  printf 'sha256=%s\ncount=%s\n' "$(sha256sum "$shift_dir/wg0.declared" | cut -d' ' -f1)" "$(grep -c . "$shift_dir/wg0.declared")" > "$shift_dir/wg0.declared.meta"
}
run() { # run <case> <mode> ; live state in $W/$1/live
  d="$W/$1"; [ "$2" = enforce ] && echo enforce > "$d/peer-reconcile.mode"
  FAKE_STATE="$d/live" WG="$W/wg" DIR="$d" STATE="$d/state" VM=testvm NO_ALERT=1 NOW=t sh "$S" wg0 2>&1 || true
}
mk() { mkdir -p "$W/$1"; decl "$W/$1" "$A 10.0.0.1/32" "$B 10.0.0.2/32,fd00::2/128" "$C 10.0.0.3/32"; }

# 1 clean: silent, report ok
mk c1; printf '%s 10.0.0.1/32\n%s 10.0.0.2/32,fd00::2/128\n' "$A" "$B" > "$W/c1/live"
o=$(run c1 report); ck "clean run: no alert" "$(printf '%s' "$o" | grep -c '^ALERT')" 0
ck "clean run: report.json undeclared_total 0" "$(grep -o '"undeclared_total":[0-9]*' "$W/c1/state/report.json")" '"undeclared_total":0'
# 2 report mode: undeclared found, NOT removed, alert at every run (twice, no dedupe)
mk c2; printf '%s 10.0.0.1/32\n%s 10.9.9.9/32\n' "$A" "$J1" > "$W/c2/live"
o1=$(run c2 report); o2=$(run c2 report)
ck "report: undeclared peer is still live" "$(grep -c "^$J1 " "$W/c2/live")" 1
ck "report: alert on the first run" "$(printf '%s' "$o1" | grep -c '^ALERT')" 1
ck "report: alert again on the second run (no 1h dedupe)" "$(printf '%s' "$o2" | grep -c '^ALERT')" 1
ck "report.json lists the undeclared key" "$(grep -c "$J1" "$W/c2/state/report.json")" 1
# 3 enforce: four junk peers all removed (no count cap), declared peers kept
mk c3; { printf '%s 10.0.0.1/32\n' "$A"; for j in $J1 $J2 $J3 $J4; do printf '%s 10.8.8.8/32\n' "$j"; done; } > "$W/c3/live"
run c3 enforce >/dev/null
ck "enforce: all 4 undeclared removed (no cap)" "$(grep -c '^j' "$W/c3/live")" 0
ck "enforce: declared peer kept" "$(grep -c "^$A " "$W/c3/live")" 1
# 4 AllowedIPs compared per key
mk c4; printf '%s 10.0.0.1/32\n%s 10.0.0.2/32,fd00::2/128,10.7.7.0/24\n' "$A" "$B" > "$W/c4/live"
o=$(run c4 report)
ck "AllowedIPs widening on a declared key is a finding" "$(printf '%s' "$o" | grep -c 'allowed_ips_mismatch=1')" 1
ck "report.json names the key" "$(grep -c "\"allowed_ips_mismatch\":\[\"$B\"\]" "$W/c4/state/report.json")" 1
# 4b a failed `allowed-ips` read is not a mismatch: retried, and reported as unreadable when it stays failed
mk c4b; printf '%s 10.0.0.1/32\n%s 10.0.0.2/32,fd00::2/128\n' "$A" "$B" > "$W/c4b/live"
cat > "$W/wgflaky" <<F
#!/bin/sh
[ "\$1 \$3" = "show allowed-ips" ] && [ ! -e "\$FAKE_STATE.\$FLAKY" ] && { [ "\$FLAKY" = once ] && : > "\$FAKE_STATE.once"; exit 1; }
exec "$W/wg" "\$@"
F
chmod +x "$W/wgflaky"
o=$(FLAKY=once WG_RETRY=0 FAKE_STATE="$W/c4b/live" WG="$W/wgflaky" DIR="$W/c4b" STATE="$W/c4b/state" VM=testvm NO_ALERT=1 NOW=t sh "$S" wg0 2>&1 || true)
ck "one failed AllowedIPs read: retried, no alert" "$(printf '%s' "$o" | grep -c '^ALERT')" 0
o=$(FLAKY=always WG_RETRY=0 FAKE_STATE="$W/c4b/live" WG="$W/wgflaky" DIR="$W/c4b" STATE="$W/c4b/state" VM=testvm NO_ALERT=1 NOW=t sh "$S" wg0 2>&1 || true)
ck "a read that stays failed: alerted as unreadable, not as a mismatch" "$(printf '%s' "$o" | grep -c 'unreadable for 2')$(printf '%s' "$o" | grep -c 'allowed_ips_mismatch=0')" 11
# 5 integrity: tampered declared list -> nothing touched even in enforce
mk c5; printf '%s 10.0.0.1/32\n%s 10.8.8.8/32\n' "$A" "$J1" > "$W/c5/live"; printf '%s 10.8.8.8/32\n' "$J1" >> "$W/c5/wg0.declared"
o=$(run c5 enforce)
ck "tampered declared list: nothing removed" "$(grep -c "^$J1 " "$W/c5/live")" 1
ck "tampered declared list: alerted" "$(printf '%s' "$o" | grep -c '^ALERT')" 1
# 6 missing declared list: nothing touched
mkdir -p "$W/c6"; printf '%s 10.0.0.1/32\n' "$J1" > "$W/c6/live"; o=$(run c6 enforce)
ck "missing declared list: nothing removed" "$(grep -c "^$J1 " "$W/c6/live")" 1
# 7 declared-but-not-live is informational, not undeclared
mk c7; printf '%s 10.0.0.1/32\n' "$A" > "$W/c7/live"; o=$(run c7 report)
ck "declared but not configured live is not a finding" "$(printf '%s' "$o" | grep -c '^ALERT')" 0
# 7b config hash: conf on disk must equal what the last deploy wrote
mk c8; printf 'Peer conf A\n' > "$W/c8/wg0.conf"; printf 'conf_sha256=%s\n' "$(sha256sum "$W/c8/wg0.conf" | cut -d' ' -f1)" >> "$W/c8/wg0.declared.meta"
printf '%s 10.0.0.1/32\n' "$A" > "$W/c8/live"
o=$(run c8 report); ck "unchanged conf: hash ok, no alert" "$(printf '%s' "$o" | grep -c '^ALERT')$(grep -c '"config_hash":"ok"' "$W/c8/state/report.json")" 01
printf 'hand edit\n' >> "$W/c8/wg0.conf"
o=$(run c8 report); ck "hand-edited conf: drift reported and alerted" "$(printf '%s' "$o" | grep -c '^ALERT')$(grep -c '"config_hash":"drift"' "$W/c8/state/report.json")" 11
# 8 priority 5 in the real alert call
ck "alert is posted at ntfy priority 5" "$(grep -c 'Priority: 5' "$S")" 1
ck "no dedupe code left" "$(grep -c 'DEDUPE\|alert_once\|MAX_REMOVE' "$S")" 0
# 9 the declared list wireguard.nix renders: run the REAL block from the nix source under a coreutils-only PATH, like the
#   home-manager activation (a first version used awk, was not on that PATH, and wrote an EMPTY list on oci-mail)
NIX="$ROOT/b_infra/_shared/vm-pilot/src/modules/network/wireguard.nix"
mkdir -p "$W/bin9" "$W/etc9"
for c in tr sort sha256sum cut grep cat tee chmod; do ln -sf "$(command -v $c)" "$W/bin9/$c"; done
sed -n '/^    DECL_TXT=\$(/,/^    \$SUDO chmod 600 "\/etc\/wireguard\/\${interfaceName}.declared"/p' "$NIX" \
  | sed "s/''\\\${/\${/g; s#/etc/wireguard#$W/etc9#g; s/\\\${interfaceName}/wg0/g" > "$W/block9.sh"
NEWCONF="$(printf '[Interface]\nPrivateKey = SECRET\n\n[Peer]\n# hub\nPublicKey = %s\nAllowedIPs = 10.0.0.0/24, fd0c:1d00::/64\nPersistentKeepalive = 25\n\n[Peer]\nPublicKey = %s\nAllowedIPs = 10.0.0.2/32\n' "$A" "$B")"
( PATH="$W/bin9"; SUDO=""; NEW_CONF="$NEWCONF"; export NEW_CONF SUDO; /bin/bash "$W/block9.sh" ) >/dev/null 2>&1 || true
ck "nix block under a coreutils-only PATH renders both peers" "$(grep -c . "$W/etc9/wg0.declared")" 2
ck "nix block: AllowedIPs without spaces" "$(grep -c "^$A 10.0.0.0/24,fd0c:1d00::/64\$" "$W/etc9/wg0.declared")" 1
ck "nix block: meta count" "$(sed -n 's/^count=//p' "$W/etc9/wg0.declared.meta")" 2
ck "nix block: meta sha256 matches the file (the reconciler's integrity check)" "$(sed -n 's/^sha256=//p' "$W/etc9/wg0.declared.meta")" "$(sha256sum "$W/etc9/wg0.declared" | cut -d' ' -f1)"
ck "nix block: never writes the private key" "$(grep -c SECRET "$W/etc9/wg0.declared" "$W/etc9/wg0.declared.meta" | grep -vc ':0')" 0
ck "nix block uses no awk" "$(sed -n '/^    DECL_TXT=\$(/,/} | sort)/p' "$NIX" | grep -c awk)" 0
# 10 per-VM mode (peer_reconcile_vms): the override beats the mesh default, only the literal enforce enforces, and every
#   field the consolidated wireguard block carried before (peer_reconcile, peers, clients, hub_address...) is still there.
NIXR="$ROOT/b_infra/_shared/vm-pilot/src/modules/network/wg-peer-reconcile.nix"
CONS="$ROOT/1_cloud-configs/dist/_cloud-data-consolidated.json"
ck "nix: the module reads peer_reconcile_vms" "$(grep -c 'wgDecl.peer_reconcile_vms or' "$NIXR")" 1
ck "nix: the mesh-wide field is still read" "$(grep -c 'wgDecl.peer_reconcile or "report"' "$NIXR")" 1
if command -v nix-instantiate >/dev/null 2>&1; then
  MODEXPR="$(sed -n '/^  wgDecl = /,/^  mode = /p' "$NIXR")"
  mode_of() { # mode_of <vm> <default> <vms-attrset>
    nix-instantiate --eval --strict --json --expr "let consolidated = { native.wireguard = { peer_reconcile = \"$2\"; peer_reconcile_vms = $3; }; }; vmName = \"$1\"; $MODEXPR in mode" 2>/dev/null | tr -d '"'
  }
  ck "mode: default report, no override -> report" "$(mode_of oci-mail report '{}')" report
  ck "mode: override enforce for this VM -> enforce" "$(mode_of oci-mail report '{ oci-mail = "enforce"; }')" enforce
  ck "mode: override for another VM does not leak" "$(mode_of oci-apps report '{ oci-mail = "enforce"; }')" report
  ck "mode: mesh default enforce applies to a VM without override" "$(mode_of oci-apps enforce '{}')" enforce
  ck "mode: a junk value is report" "$(mode_of oci-mail report '{ oci-mail = "yes"; }')" report
else
  echo "  note nix-instantiate not found: per-VM mode evaluation skipped (the static checks above ran)"
fi
ck "consolidated keeps every wireguard field" "$(node -e '
const w=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")).native.wireguard;
const need=["subnet","port","hub","hub_address","direct_spoke_peers","peer_reconcile","peer_reconcile_vms","peers","clients"];
console.log(need.filter(k=>!(k in w)).join(",")||"none")' "$CONS")" none
ck "consolidated peer_reconcile_vms only carries enforce" "$(node -e '
const w=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")).native.wireguard;
console.log(Object.values(w.peer_reconcile_vms).every(v=>v==="enforce")?"ok":"bad")' "$CONS")" ok
ck "consolidated peer_reconcile_vms equals mesh.json (enforce entries)" "$(node -e '
const fs=require("fs");const m=JSON.parse(fs.readFileSync(process.argv[1]+"/mesh.json","utf8")).meshes.wg0.peer_reconcile_vms||{};
const c=JSON.parse(fs.readFileSync(process.argv[2],"utf8")).native.wireguard.peer_reconcile_vms;
// Same entries, whatever the key order: the consolidated file is emitted with sorted keys (oci-analytics, oci-apps,
// oci-mail) while mesh.json lists them in rollout order, so a JSON.stringify of the two objects compared the order,
// not the declaration. Compare the sorted entry lists.
const norm=o=>JSON.stringify(Object.entries(o).sort(([a],[b])=>a<b?-1:a>b?1:0));
const e=Object.fromEntries(Object.entries(m).filter(([,v])=>v==="enforce"));
console.log(norm(e)===norm(c)?"ok":"bad")' "$ROOT" "$CONS")" ok
echo "wg-peer-reconcile: passed $pass, failed $fail"; [ "$fail" -eq 0 ]
