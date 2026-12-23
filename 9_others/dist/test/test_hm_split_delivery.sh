#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_hm_split_delivery.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2166 A2: split home-manager delivery. A hosted job exports the closure (no WireGuard key); a job on the oci-apps-ship runner
# streams it into the VM with `zstd -d | ssh <vm> nix-store --import` and activates. The oci-apps disk never holds a nix store.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WF="$ROOT/1_cicd/src/cicd/ship-home-manager.yml"
CL="$ROOT/1_cicd/src/scripts/cloud-ship-nix-homemanager-step-deploy-closure.sh"
AC="$ROOT/1_cicd/src/scripts/cloud-ship-nix-homemanager-step-deploy-activate.sh"
EN="$ROOT/1_cicd/src/scripts/cloud-ship-nix-homemanager-engine.sh"
SP="$ROOT/1_cicd/src/scripts/cloud-ship-hm-split.sh"
pass=0; fail=0
ck() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "  ok   $1"; else fail=$((fail+1)); echo "  FAIL $1 (want '$3', got '$2')"; fi; }
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT

# the guards, as functions of the files so a mutation can feed a changed copy
export_step()  { awk '/- name: Export closure \(split delivery\)/{f=1;next} f&&/^      - name:/{exit} f' "$1"; }
import_job()   { awk '/^  import:/{f=1} f' "$1"; }
guards() {  # <wf> <closure.sh> <activate.sh> <engine.sh>; prints one token per violated rule
  local wf="$1" cl="$2" ac="$3" en="$4" imp exp fn
  exp=$(export_step "$wf"); imp=$(import_job "$wf")
  printf '%s' "$exp" | grep -qE 'WG_PRIVATE_KEY: \${{|OCI_SSH_KEY|GCP_PROXY_SSH_KEY|SOPS_AGE_KEY|(^|[ ;|&])ssh ' && echo EXPORT_HAS_KEY_OR_SSH
  printf '%s' "$exp" | grep -q 'HM_MODE=export' || echo EXPORT_NOT_EXPORT_MODE
  printf '%s' "$imp" | grep -q 'runs-on: \[self-hosted, oci-apps-ship\]' || echo IMPORT_NOT_ON_SHIP_RUNNER
  printf '%s' "$imp" | grep -q 'WG_PRIVATE_KEY' && echo IMPORT_HAS_WG_KEY
  printf '%s' "$imp" | grep -qE 'nix copy|nix-store --import|nix-store --export' && echo IMPORT_JOB_RUNS_NIX_LOCALLY
  printf '%s' "$imp" | grep -q "trap 'rm -rf \"\$HM_ART\"' EXIT" || echo IMPORT_NO_TRAP
  printf '%s' "$imp" | grep -q 'group: ship-deploy-\${{ matrix.vm }}' || echo IMPORT_NO_PER_VM_GROUP
  printf '%s' "$imp" | grep -q 'ship_runner_preflight "' || echo IMPORT_NO_DISK_PREFLIGHT
  printf '%s' "$imp" | grep -q 'ship_burst_stop' || echo IMPORT_NO_BURST_RECORD
  fn=$(awk '/^hm_closure_import\(\)/{f=1} f{print} f&&/^}/{exit}' "$cl")
  printf '%s' "$fn" | grep -q 'zstd -dc .* | ssh .*nix-store --import' || echo IMPORT_NOT_STREAMED
  printf '%s' "$fn" | grep -qE 'nix copy|nix-store --import.*<|mktemp|> *"?\$_d/[a-z]' && echo IMPORT_FN_WRITES_OR_COPIES
  grep -q 'HM_IMPORT_DIR' "$ac" || echo ACTIVATE_NOT_WIRED
  grep -q '^    ship-import)' "$en" || echo ENGINE_NO_SHIP_IMPORT
  awk '/^    ship-import\)/{f=1} f&&/;;/{exit} f' "$en" | grep -qE 'step_build|step_docker_package|nix copy' && echo SHIP_IMPORT_BUILDS
}
base=$(guards "$WF" "$CL" "$AC" "$EN"); ck "split delivery guards: clean tree has no violation" "$base" ""

# mutations, one per rule
mut() { # <name> <expected token> <file var> <sed expr>
  local n="$1" want="$2" f="$3" e="$4"; cp "$WF" "$W/wf"; cp "$CL" "$W/cl"; cp "$AC" "$W/ac"; cp "$EN" "$W/en"
  sed -i "$e" "$W/$f"; ck "mutation: $n" "$(guards "$W/wf" "$W/cl" "$W/ac" "$W/en" | grep -c "^$want\$")" 1
}
mut "export step gets the WG key" EXPORT_HAS_KEY_OR_SSH wf '/name: Export closure (split delivery)/,/Upload closure artifact/ s|GITHUB_ACTOR: \${{ github.actor }}|GITHUB_ACTOR: ${{ github.actor }}\n          WG_PRIVATE_KEY: ${{ secrets.WG_PRIVATE_KEY }}|'
mut "export step is not export mode" EXPORT_NOT_EXPORT_MODE wf 's|HM_MODE=export|HM_MODE=ship|'
mut "import job leaves the ship runner" IMPORT_NOT_ON_SHIP_RUNNER wf 's|runs-on: \[self-hosted, oci-apps-ship\]|runs-on: ubuntu-latest|'
mut "import job gets the WG key" IMPORT_HAS_WG_KEY wf 's|HM_ART: \${{ runner.temp }}/hm-closure|HM_ART: ${{ runner.temp }}/hm-closure\n          WG_PRIVATE_KEY: ${{ secrets.WG_PRIVATE_KEY }}|'
mut "import job runs nix copy locally" IMPORT_JOB_RUNS_NIX_LOCALLY wf 's|bash 1_cicd/src/scripts/cloud-ship-orchestrate-homemanager.sh "\${{ matrix.vm }}"|nix copy --from file:///x /nix/store/y|'
mut "import job imports locally" IMPORT_JOB_RUNS_NIX_LOCALLY wf 's|export HM_MODE=ship-import|nix-store --import < f; export HM_MODE=ship-import|'
mut "artifact temp file has no trap" IMPORT_NO_TRAP wf "s|trap 'rm -rf \"\$HM_ART\"' EXIT|true|"
mut "import job has no per-VM group" IMPORT_NO_PER_VM_GROUP wf 's|group: ship-deploy-\${{ matrix.vm }}|group: x|'
mut "import job skips the disk preflight" IMPORT_NO_DISK_PREFLIGHT wf 's|ship_runner_preflight "|true "|'
mut "import job does not record its burst" IMPORT_NO_BURST_RECORD wf 's|ship_burst_stop|true|'
mut "closure is not streamed" IMPORT_NOT_STREAMED cl 's/zstd -dc "\$_d\/closure.nar.zst" | ssh/cat "$_d\/closure.nar.zst" | ssh/'
mut "import function writes a temp file" IMPORT_FN_WRITES_OR_COPIES cl 's|^    local _rc$|    local _rc; t=$(mktemp)|'
mut "activate not wired to the import" ACTIVATE_NOT_WIRED ac 's/HM_IMPORT_DIR/HM_X/g'
mut "engine has no ship-import mode" ENGINE_NO_SHIP_IMPORT en 's/^    ship-import)/    ship-importx)/'
mut "ship-import builds locally" SHIP_IMPORT_BUILDS en '/^    ship-import)/,/;;/ s|CURRENT_STEP=secrets; step_secrets|CURRENT_STEP=build; step_build|'

# decision script
d() { env HM_SPLIT_VMS="oci-mail oci-analytics" HM_SPLIT_DEFAULT="$3" bash "$SP" "$1" "$2"; }
ck "decision: a split VM with the input on" "$(d oci-mail true false)" on
ck "decision: a split VM, no input, default off" "$(d oci-analytics false false)" off
ck "decision: a split VM, default on" "$(d oci-analytics false true)" on
ck "decision: oci-apps is never split" "$(d oci-apps true true)" off
ck "decision: gcp-proxy is never split" "$(d gcp-proxy true true)" off

# functional: the stream really is zstd -d | ssh nix-store --import, delta-free, with the artifact as the only file
mkdir -p "$W/bin" "$W/art"; head -c 300000 /dev/urandom > "$W/raw"; zstd -q -c "$W/raw" > "$W/art/closure.nar.zst"; echo /nix/store/aaaa-home-manager-generation > "$W/art/activation-path"
cat > "$W/bin/ssh" <<'F'
#!/bin/bash
# fake ssh: logs the remote command, swallows stdin, records its size when it is the import
cmd="${@: -1}"; echo "$cmd" >> "$FAKE_LOG"
case "$cmd" in
  *"nix-store --import"*) wc -c > "$FAKE_IMPORT_BYTES" ;;
  *"put /tmp/.hm-activation-path"*) cat >/dev/null; echo "put ok" ;;
  *) cat >/dev/null ;;
esac
exit 0
F
chmod +x "$W/bin/ssh"
H="$W/h.sh"; cat > "$H" <<F
log() { echo "\$*"; }
SSH_OPTS=""; DEPLOY_HOST=vm; HM_XFER_RECV=/tmp/recv.sh
. "$CL"
hm_edge_guard() { return 0; }
hm_closure_import "$W/art"
F
o=$(PATH="$W/bin:$PATH" FAKE_LOG="$W/log" FAKE_IMPORT_BYTES="$W/bytes" bash "$H" 2>&1); rc=$?
ck "functional: import returns 0" "$rc" 0
ck "functional: the VM received the whole decompressed export" "$(cat "$W/bytes" 2>/dev/null | tr -d ' ')" "300000"
ck "functional: nix-store --import ran as root on the VM" "$(grep -c 'sudo /nix/var/nix/profiles/default/bin/nix-store --import' "$W/log")" 1
ck "functional: the activation path was handed over" "$(grep -c 'put /tmp/.hm-activation-path' "$W/log")" 1
rm -f "$W/art/activation-path"; PATH="$W/bin:$PATH" FAKE_LOG="$W/log" FAKE_IMPORT_BYTES="$W/bytes" bash "$H" >/dev/null 2>&1; ck "functional: no artifact metadata fails closed" "$?" 1
echo "hm-split-delivery: passed $pass, failed $fail"; [ "$fail" -eq 0 ]
