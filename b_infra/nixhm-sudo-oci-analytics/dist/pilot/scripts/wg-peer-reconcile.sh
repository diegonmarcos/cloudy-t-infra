#!/bin/sh

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : b_infra/nixhm-sudo-oci-analytics/src/pilot/scripts/wg-peer-reconcile.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-nix-homemanager-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# wg-peer-reconcile (#2166): ONLY peers declared in mesh.json can be peers. Runs from a systemd timer every 5 minutes.
#
# Inputs, both rendered by the home-manager wireguard module from the SAME text that becomes <if>.conf:
#   /etc/wireguard/<if>.declared       one line per declared peer:  <public key> <AllowedIPs, comma separated, sorted>
#   /etc/wireguard/<if>.declared.meta  sha256 and line count of the declared file, written in the same activation
#   /etc/wireguard/peer-reconcile.mode the literal "enforce", or anything else = report
# It compares them with the LIVE state (`wg show <if> peers` and `wg show <if> allowed-ips`; never `wg show dump`,
# never a private key or PSK) and writes $STATE/report.json:
#   undeclared  live key not in the declared file
#   allowed_ips_mismatch  declared key whose live AllowedIPs differ from the declared ones
#   missing     declared key that is not configured live (informational, never counted as undeclared)
#   config_hash ok|drift|n/a: <if>.conf on disk vs conf_sha256 in the meta written by the last deploy (drift = hand edit)
# Integrity, not a count cap: the declared file must match its meta (sha256 and line count) and be non-empty. If it
# does not, NOTHING is touched or removed and a top-priority alert goes out, because the list itself is suspect.
# Only enforce mode, with a verified declared file, removes undeclared peers (`wg set <if> peer <key> remove`);
# there is no limit on how many, so four junk peers can no longer switch removal off.
# Alert: every run that has a finding (undeclared, mismatch, integrity failure, removal) posts at ntfy priority 5
# (max), no de-duplication, through the existing path (WG-direct ntfy first, public edge second, topic health_mesh).
# Env (overridable for tests): WG DIR STATE NTFY_WG_BASE NTFY_BASE TOPIC VM NO_ALERT NOW.
set -u
WG="${WG:-wg}"
DIR="${DIR:-/etc/wireguard}"
STATE="${STATE:-/var/lib/wg-peer-reconcile}"
NTFY_WG_BASE="${NTFY_WG_BASE:-http://10.0.0.6:8090}"
NTFY_BASE="${NTFY_BASE:-https://rss.diegonmarcos.com}"
TOPIC="${TOPIC:-health_mesh}"
VM="${VM:-$(hostname -s 2>/dev/null || echo unknown)}"
MODE=report
[ -f "$DIR/peer-reconcile.mode" ] && [ "$(tr -d '[:space:]' < "$DIR/peer-reconcile.mode")" = enforce ] && MODE=enforce
mkdir -p "$STATE" 2>/dev/null || true
NOW="${NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}"

alert() { # alert <title> <body>; priority 5, every time
  if [ -n "${NO_ALERT:-}" ]; then echo "ALERT $1: $2"; return 0; fi
  for _b in "$NTFY_WG_BASE" "$NTFY_BASE"; do
    curl -sf --max-time 5 -X POST "$_b/$TOPIC" -H "Title: [$VM] $1" -H "Priority: 5" -H "Tags: wireguard,peers,$VM" -d "$2" >/dev/null 2>&1 && return 0
  done
  echo "alert not delivered: $1" >&2
  return 1
}

jlist() { # jlist <items...> -> "a","b"
  _o=""; for _i in "$@"; do _o="${_o:+$_o,}\"$_i\""; done; printf '%s' "$_o"
}
sorted_csv() { tr ', ' '\n\n' | grep . | sort -u | paste -sd, -; }

if [ "$#" -gt 0 ]; then IFACES="$*"; else IFACES=$($WG show interfaces 2>/dev/null); fi
if [ -z "$IFACES" ]; then echo "no wireguard interface here"; printf '{"schema":"wg-peer-reconcile/v1","vm":"%s","generated_at":"%s","mode":"%s","interfaces":{},"undeclared_total":0,"findings":0}\n' "$VM" "$NOW" "$MODE" > "$STATE/report.json" 2>/dev/null; exit 0; fi

rc=0; total_und=0; findings=0; body=""; sections=""
for IF in $IFACES; do
  DECL="$DIR/$IF.declared"; META="$DIR/$IF.declared.meta"
  integ=ok; why=""
  if [ ! -s "$DECL" ]; then integ=fail; why="declared list missing or empty"
  elif [ ! -s "$META" ]; then integ=fail; why="declared.meta missing"
  else
    want_sha=$(sed -n 's/^sha256=//p' "$META"); want_n=$(sed -n 's/^count=//p' "$META")
    have_sha=$(sha256sum "$DECL" | cut -d' ' -f1); have_n=$(grep -c . "$DECL")
    [ "$want_sha" = "$have_sha" ] || { integ=fail; why="declared list sha256 differs from its meta"; }
    [ "$have_n" -ge 1 ] || { integ=fail; why="declared list has no peer"; }
    [ "$want_n" = "$have_n" ] || { integ=fail; why="${why:+$why; }declared count $have_n != meta $want_n"; }
  fi
  if [ "$integ" = fail ]; then
    echo "[$IF] INTEGRITY FAIL ($why): nothing touched"
    sections="${sections:+$sections,}\"$IF\":{\"integrity\":\"fail\",\"reason\":\"$why\",\"mode\":\"$MODE\"}"
    findings=$((findings+1)); body="$body $IF integrity failure ($why);"; rc=1; continue
  fi
  # config hash: the interface config on disk must still be the one the last deploy wrote (a hand edit of
  # /etc/wireguard/<if>.conf survives until the next deploy, so it is reported; nothing is rewritten here)
  chash=n/a; want_conf=$(sed -n 's/^conf_sha256=//p' "$META")
  if [ -n "$want_conf" ] && [ -f "$DIR/$IF.conf" ]; then
    if [ "$(sha256sum "$DIR/$IF.conf" | cut -d' ' -f1)" = "$want_conf" ]; then chash=ok; else chash=drift; fi
  fi
  LIVE=$($WG show "$IF" peers 2>/dev/null | sort -u)
  # A failed or partial read lists fewer keys than `peers` did (oci-analytics, mid-deploy: every declared peer read as a
  # mismatch once). Read again; a list that stays short is reported as unreadable, never as a mismatch.
  unread=0
  for try in 1 2 3; do
    LIVEIPS=$($WG show "$IF" allowed-ips 2>/dev/null)
    unread=0
    for k in $LIVE; do printf '%s\n' "$LIVEIPS" | awk -v k="$k" '$1==k{f=1} END{exit !f}' || unread=$((unread+1)); done
    [ "$unread" -eq 0 ] && break
    [ "$try" -eq 3 ] || sleep "${WG_RETRY:-5}"
  done
  und=""; mism=""; missing=""
  live_n=0
  for k in $LIVE; do
    live_n=$((live_n+1))
    dline=$(awk -v k="$k" '$1==k{print;exit}' "$DECL")
    if [ -z "$dline" ]; then und="$und $k"; continue; fi
    dips=$(printf '%s' "$dline" | cut -d' ' -f2- | sorted_csv)
    lips=$(printf '%s\n' "$LIVEIPS" | awk -v k="$k" '$1==k{$1="";print}' | sorted_csv)
    [ "$unread" -gt 0 ] || [ "$dips" = "$lips" ] || mism="$mism $k"
  done
  while read -r dk _; do [ -n "$dk" ] && { printf '%s\n' "$LIVE" | grep -qxF "$dk" || missing="$missing $dk"; }; done < "$DECL"
  n_und=0; for _ in $und; do n_und=$((n_und+1)); done
  n_mm=0; for _ in $mism; do n_mm=$((n_mm+1)); done
  decl_n=$(grep -c . "$DECL")
  echo "[$IF] mode=$MODE live=$live_n declared=$decl_n undeclared=$n_und allowed_ips_mismatch=$n_mm"
  removed=""
  if [ "$MODE" = enforce ] && [ "$n_und" -gt 0 ]; then
    for k in $und; do
      if $WG set "$IF" peer "$k" remove; then removed="$removed $k"; echo "[$IF] removed undeclared peer $(printf '%s' "$k" | cut -c1-8).."; else echo "[$IF] FAILED to remove $(printf '%s' "$k" | cut -c1-8).."; fi
    done
  fi
  sections="${sections:+$sections,}\"$IF\":{\"integrity\":\"ok\",\"config_hash\":\"$chash\",\"mode\":\"$MODE\",\"live\":$live_n,\"declared\":$decl_n,\"undeclared\":[$(jlist $und)],\"allowed_ips_mismatch\":[$(jlist $mism)],\"missing\":[$(jlist $missing)],\"removed\":[$(jlist $removed)]}"
  total_und=$((total_und+n_und))
  if [ "$unread" -gt 0 ]; then findings=$((findings+1)); rc=2; body="$body $IF: AllowedIPs unreadable for $unread peer(s), not compared;"; fi
  if [ "$chash" = drift ]; then findings=$((findings+1)); rc=2; body="$body $IF: config file differs from the last deploy (hand edit?);"; fi
  if [ "$n_und" -gt 0 ] || [ "$n_mm" -gt 0 ]; then
    findings=$((findings+1)); rc=2
    short=""; for k in $und $mism; do short="$short $(printf '%s' "$k" | cut -c1-8).."; done
    body="$body $IF: $n_und undeclared, $n_mm AllowedIPs mismatch ($MODE$( [ -n "$removed" ] && echo ", removed" )):$short;"
  fi
done
printf '{"schema":"wg-peer-reconcile/v1","vm":"%s","generated_at":"%s","mode":"%s","interfaces":{%s},"undeclared_total":%s,"findings":%s}\n' "$VM" "$NOW" "$MODE" "$sections" "$total_und" "$findings" > "$STATE/report.json.tmp" 2>/dev/null && mv "$STATE/report.json.tmp" "$STATE/report.json"
if [ "$findings" -gt 0 ]; then alert "wg peers: $findings finding(s)" "$VM mode=$MODE:$body"; fi
exit $rc
