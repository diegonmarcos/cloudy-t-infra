#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_log_shipper_buffer_profile.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2063 (option 1-A, hub to e2-micro): the fluent-bit log shipper on the hub gcp-proxy runs a LEAN buffer
# profile: 5MB Mem_Buf_Limit per input, filesystem buffering under storage.path, at most 4 chunks and a
# 2M backlog in RAM. Every other VM keeps the previous default (8MB, memory buffering, 128 chunks, 4M).
# The tester renders the REAL template with the REAL awk program from log-shipper.nix for both profiles
# (the Nix `${buf.*}` values are taken from the module's own `buf` attrset), checks that no placeholder
# survives, checks the values, and checks that default.nix selects lean for gcp-proxy only. Each check is
# proven red by a mutation of a copy of the sources.
# Usage: bash 9_others/test/test_log_shipper_buffer_profile.sh
set -u
ROOT="$(cd "$(dirname "$0")" && pwd)"
while [ ! -d "$ROOT/b_infra/_shared/vm-pilot/src/modules" ] && [ "$ROOT" != "/" ]; do ROOT="$(dirname "$ROOT")"; done
M="$ROOT/b_infra/_shared/vm-pilot/src/modules"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

# profile <nix-file> <lean|default> -> "mem storage chunks backlog" from the module's buf attrset
profile() {
  local line
  if [ "$2" = lean ]; then line="$(grep -m1 -A1 'buf = if lean' "$1" | tail -1)"
  else line="$(grep -m1 -A2 'buf = if lean' "$1" | tail -1)"; fi
  printf '%s\n' "$line" | sed -E 's/.*mem = "([^"]*)".*storage = "([^"]*)".*chunks = "([^"]*)".*backlog = "([^"]*)".*/\1 \2 \3 \4/'
}
# render <nix-file> <tpl> <lean|default> -> rendered conf on stdout, using the awk body from the module
render() {
  local prog p
  prog="$(awk '/^      \{$/{p=1} p{print} p && /^    '"'"' "\$CONF_TPL"/{exit}' "$1" | sed '$d')"
  read -r mbl sty mcu bml <<<"$(profile "$1" "$3")"
  awk -v zu=U -v zp=P -v hst=H -v pf=/pf -v mbl="$mbl" -v sty="$sty" -v mcu="$mcu" -v bml="$bml" "$prog" "$2"
}

run_checks() { # run_checks <log-shipper.nix> <tpl> <default.nix>
  local N="$1" TPL="$2" D="$3" bad=0 lean def
  lean="$(render "$N" "$TPL" lean 2>/dev/null)"; def="$(render "$N" "$TPL" default 2>/dev/null)"
  for out in "$lean" "$def"; do
    printf '%s\n' "$out" | grep -v '^ *#' | grep -q '{[A-Z_]*}' && { echo "  FAIL 1 a placeholder survives the render"; bad=$((bad+1)); }
  done
  [ "$(printf '%s\n' "$lean" | grep -c '^ *Mem_Buf_Limit *5MB$')" = 2 ] || { echo "  FAIL 2 lean: both inputs Mem_Buf_Limit 5MB"; bad=$((bad+1)); }
  [ "$(printf '%s\n' "$lean" | grep -c '^ *storage.type *filesystem$')" = 2 ] || { echo "  FAIL 2 lean: both inputs buffer on the filesystem"; bad=$((bad+1)); }
  printf '%s\n' "$lean" | grep -q '^ *storage.max_chunks_up 4$' || { echo "  FAIL 2 lean: storage.max_chunks_up 4"; bad=$((bad+1)); }
  printf '%s\n' "$lean" | grep -q '^ *storage.backlog.mem_limit 2M$' || { echo "  FAIL 2 lean: backlog mem 2M"; bad=$((bad+1)); }
  printf '%s\n' "$lean" | grep -q '^ *storage.path *\/var\/lib\/fluent-bit\/storage$' || { echo "  FAIL 2 lean: storage.path kept"; bad=$((bad+1)); }
  [ "$(printf '%s\n' "$def" | grep -c '^ *Mem_Buf_Limit *8MB$')" = 2 ] || { echo "  FAIL 3 default: both inputs 8MB as before"; bad=$((bad+1)); }
  [ "$(printf '%s\n' "$def" | grep -c '^ *storage.type *memory$')" = 2 ] || { echo "  FAIL 3 default: memory buffering as before"; bad=$((bad+1)); }
  printf '%s\n' "$def" | grep -q '^ *storage.backlog.mem_limit 4M$' || { echo "  FAIL 3 default: backlog 4M as before"; bad=$((bad+1)); }
  grep -q '^ *MemoryMax=${memMax}$' "$N" && grep -q 'memMax ? "64M"' "$N" && grep -q '^ *MemorySwapMax=0$' "$N" || { echo "  FAIL 4 unit caps MemoryMax (default 64M, parameterised) + MemorySwapMax=0 kept"; bad=$((bad+1)); }
  grep -q 'lean = vmName == "gcp-proxy"' "$D" && grep -q 'vmName == "oci-apps" then { lean = true; memMax = "96M"; }' "$D" || { echo "  FAIL 5 default.nix selects lean for gcp-proxy and oci-apps (96M) only"; bad=$((bad+1)); }
  grep -q 'else if vmName == "oci-mail" then { lean = false; memMax = "96M"; }' "$D" || { echo "  FAIL 5b oci-mail keeps the default buffers with a 96M cap"; bad=$((bad+1)); }
  # 6: OpenObserve runs with ZO_BASE_URI=/openobserve, so every ingest URI needs that prefix (404 incident 2026-12-16)
  [ "$(printf '%s\n' "$lean" "$def" | grep -c '^ *URI  *\/openobserve\/api\/default\/[a-z_]*\/_json$')" = 4 ] || { echo "  FAIL 6 both outputs POST under /openobserve/api/default/ (ZO_BASE_URI)"; bad=$((bad+1)); }
  printf '%s\n' "$lean" | grep -q '^ *URI  *\/api\/' && { echo "  FAIL 6 an output still uses the bare /api/ path"; bad=$((bad+1)); }
  return $bad
}

echo "── real sources"
run_checks "$M/agents/log-shipper.nix" "$M/scripts/log-shipper.conf.tpl" "$M/default.nix" || { echo "FAIL: checks red on the real sources"; exit 1; }
echo "  ok   all checks green"

weak=0
mut() { # mut <name> <n|t|d> <sed>
  rm -rf "$T/m"; mkdir -p "$T/m"
  cp "$M/agents/log-shipper.nix" "$T/m/n"; cp "$M/scripts/log-shipper.conf.tpl" "$T/m/t"; cp "$M/default.nix" "$T/m/d"
  sed -i "$3" "$T/m/$2"
  if cmp -s "$T/m/$2" "$M/$( case $2 in n) echo agents/log-shipper.nix;; t) echo scripts/log-shipper.conf.tpl;; d) echo default.nix;; esac )"; then
    echo "  FAIL mutation '$1' did not apply"; weak=$((weak+1)); return; fi
  if run_checks "$T/m/n" "$T/m/t" "$T/m/d" >/dev/null; then echo "  FAIL mutation '$1' NOT caught"; weak=$((weak+1)); else echo "  ok   mutation '$1' caught"; fi
}
echo "── mutations"
mut "lean back to 8MB"                n 's/mem = "5MB"/mem = "8MB"/'
mut "lean buffers in memory"          n '0,/storage = "filesystem"/s//storage = "memory"/'
mut "lean chunk cap dropped"          n 's/chunks = "4"; /chunks = "128";/'
mut "MEM_BUF_LIMIT not substituted"   n 's/while ((i = index(line, "{MEM_BUF_LIMIT}")) > 0)/while (0)/'
mut "one input hardcodes 8MB"         t '0,/Mem_Buf_Limit    {MEM_BUF_LIMIT}/s//Mem_Buf_Limit    8MB/'
mut "one input loses storage.type"    t '0,/    storage.type     {STORAGE_TYPE}/{/    storage.type     {STORAGE_TYPE}/d}'
mut "default profile changed"         n 's/mem = "8MB"; storage = "memory"/mem = "5MB"; storage = "memory"/'
mut "swap allowed"                    n 's/^    MemorySwapMax=0$/    MemorySwapMax=64M/'
mut "hub not lean"                    d 's/lean = vmName == "gcp-proxy"/lean = false/'
mut "oci-apps not lean"               d 's/then { lean = true; memMax = "96M"; }/then { lean = false; memMax = "96M"; }/'
mut "oci-mail cap back to 64M"        d 's/vmName == "oci-mail" then { lean = false; memMax = "96M"; }/vmName == "oci-mail" then { lean = false; memMax = "64M"; }/'
mut "oci-mail made lean"              d 's/vmName == "oci-mail" then { lean = false;/vmName == "oci-mail" then { lean = true;/'
mut "URI loses OpenObserve base"      t '0,/URI              \/openobserve\/api/s//URI              \/api/'
mut "memMax param dropped"          n 's/^    MemoryMax=${memMax}$/    MemoryMax=64M/'
[ "$weak" -eq 0 ] || { echo "FAIL: $weak mutation(s) weak"; exit 1; }
echo "PASS: hub + oci-apps log shipper buffers are lean, oci-apps and oci-mail capped at 96M, other VMs unchanged, every mutation red"
