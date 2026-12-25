#!/bin/sh

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/ghcr-artifacts-runner-label.test.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# Regression test for PLAN-ghcr-artifacts.md item 4: an optional
# vms.<host>.runner_label lets the split ship.yml `deploy` job run directly
# on a self-hosted runner living on that VM (docker socket local — no
# ssh/rsync/WG), while staying behaviour-neutral (ubuntu-latest + the mesh
# path, exactly as today) for every host that doesn't set one.
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SHIP_YML="$ROOT/1_cicd/src/cicd/ship.yml"
DERIVE_TS="$ROOT/1_cloud-configs/src/derive/cloud-data-config-consolidated.ts"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT INT TERM
pass=0; fail=0
ck() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "  ok   $1"; \
       else fail=$((fail+1)); echo "  FAIL $1 (want '$3', got '$2')"; fi; }

# ── 1) derive: runner_label propagated from vm.runner_label, not vm.gha.* ──
ck "consolidator reads vm.runner_label (top-level, not under .gha)" \
   "$([ "$(grep -c 'vm.runner_label ? { runner_label: vm.runner_label }' "$DERIVE_TS")" -ge 1 ] && echo yes || echo no)" "yes"

# ── 2) detect: RUNNER_LABEL_MAP built from the SAME GHA_CONFIG this step
#      already loaded (no new file to fail-open on) ──
# #2249: exactly three assignments, each pinned whole: the map from GHA_CONFIG, the declared temporary hosted fallback,
# and the by-hand workflow_dispatch input hosted=true
ck "detect builds a runner_label map from GHA_CONFIG" \
   "$(grep -cF 'RUNNER_LABEL_MAP=$(jq -c '"'"'.vms | with_entries(.value = (.value.runner_label // ""))'"'"' "$GHA_CONFIG")' "$SHIP_YML")" "1"
ck "the hosted fallback is read from config.json native.ship_hosted_fallback" \
   "$(grep -cF 'HOSTED=$(jq -c '"'"'.native.ship_hosted_fallback.vms // []'"'"' config.json)' "$SHIP_YML")" "1"
ck "the fallback only empties the labels of the listed VMs" \
   "$(grep -cF 'RUNNER_LABEL_MAP=$(jq -c --argjson h "$HOSTED" '"'"'reduce $h[] as $v (.; .[$v] = "")'"'"' <<<"$RUNNER_LABEL_MAP")' "$SHIP_YML")" "1"
ck "only hosted=true (a manual dispatch input) empties every label" \
   "$(grep -cF 'if [ "${SHIP_INPUT_HOSTED:-}" = "true" ]; then RUNNER_LABEL_MAP=$(jq -c '"'"'with_entries(.value = "")'"'"' <<<"$RUNNER_LABEL_MAP"); fi' "$SHIP_YML")" "1"
ck "the hosted input comes from the dispatch and defaults to false" \
   "$(grep -cF 'SHIP_INPUT_HOSTED: ${{ github.event.inputs.hosted }}' "$SHIP_YML")/$(grep -A4 '^      hosted:' "$SHIP_YML" | grep -c 'default: false')" "1/1"
ck "nothing else assigns the label map" "$(grep -c 'RUNNER_LABEL_MAP=' "$SHIP_YML")" "3"
ck "the declared fallback entries are exactly oci-analytics and oci-mail" \
   "$(jq -c '.native.ship_hosted_fallback.vms // []' "$(dirname "$0")/../../config.json")" '["oci-analytics","oci-mail"]'
ck "matrix entries carry runner_label (default empty string)" \
   "$(grep -c 'else (\$runner_label_map\[.vm\] // "") end) as \$rl | {.*runner_label: \$rl,' "$SHIP_YML")" "1"  # #2166: the label is dropped for a leg that deploys the runner itself (test_ship_runner_not_self.sh); the deploy lanes (#2178) bind it once as $rl and reuse it for deploy_group, so the empty default and the map lookup are asserted on that form

# ── 3) deploy job: runs-on falls back to ubuntu-latest when label is empty ──
ck "deploy runs-on uses matrix.runner_label with ubuntu-latest fallback" \
   "$(grep -c "runs-on: \${{ matrix.runner_label || 'ubuntu-latest' }}" "$SHIP_YML")" "1"

# ── 4) deploy job: WG_PRIVATE_KEY empties out when a label is set ──
# #2124: also emptied when the declared CI transport is the wg-public bridge (steps.mesh builder_wg=off).
ck "WG_PRIVATE_KEY is gated on an empty runner_label" \
   "$(grep -c "WG_PRIVATE_KEY: \${{ matrix.runner_label == '' && steps.mesh.outputs.builder_wg != 'off' && secrets.WG_PRIVATE_KEY || '' }}" "$SHIP_YML")" "1"

# ── 5) build job is untouched by any of this — it never had a runner_label
#      concept and must not gain one (build never deploys). Stop the range at
#      deploy's own leading comment block (not the literal "  deploy:" line)
#      since that comment mentions runner_label in prose while explaining the
#      deferred digest-pinning work — semantically deploy's, not build's.
ck "build job section has no runner_label reference" \
   "$(awk '/^  build:/{f=1} /^  # ── Deploy:/{f=0} f' "$SHIP_YML" | grep -c runner_label)" "0"

# ── 6) EXECUTED: the exact jq expressions used for the label map + matrix
#      fallback behave correctly for absent / present / empty-string cases ──
run_label_map() { # $1 = GHA_CONFIG json -> prints RUNNER_LABEL_MAP
  echo "$1" | jq -c '.vms | with_entries(.value = (.value.runner_label // ""))'
}
ck "no runner_label key at all -> empty string" \
   "$(run_label_map '{"vms":{"oci-apps":{"user":"ubuntu"}}}')" '{"oci-apps":""}'
ck "runner_label present -> passed through" \
   "$(run_label_map '{"vms":{"oci-apps":{"runner_label":"oci-apps-arm64"}}}')" '{"oci-apps":"oci-apps-arm64"}'

run_matrix_runner_label() { # $1=label_map $2=vm -> prints the matrix field's value
  jq -rn --argjson runner_label_map "$1" --arg vm "$2" '($runner_label_map[$vm] // "")'
}
ck "matrix field resolves to empty for an unmapped vm" "$(run_matrix_runner_label '{}' 'oci-apps')" ""
ck "matrix field resolves to the mapped label" \
   "$(run_matrix_runner_label '{"oci-apps":"oci-apps-arm64"}' 'oci-apps')" "oci-apps-arm64"

# ── 7) EXECUTED against GitHub: every configured runner_label must be a LABEL an
#      online self-hosted runner carries. runs-on matches labels, never names —
#      on 2026-08-26 the runner NAME (oci-apps-arm64) was configured and every
#      Deploy → oci-apps job queued forever (runs 32901095005, 32923957432).
#      Skips (does not fail) when gh is unavailable/unauthenticated so the suite
#      stays runnable offline; CI has gh.
CONFIG="$ROOT/config.json"
LABELS_CONFIGURED=$(jq -r '.vms | to_entries[] | select(.value.runner_label != null and .value.runner_label != "") | "\(.key)=\(.value.runner_label)"' "$CONFIG" 2>/dev/null)
if [ -n "$LABELS_CONFIGURED" ]; then
  if RUNNERS=$(gh api repos/diegonmarcos/cloudy-t-infra/actions/runners --jq '.runners[] | select(.status=="online") | .labels[].name' 2>/dev/null) && [ -n "$RUNNERS" ]; then
    for _kv in $LABELS_CONFIGURED; do
      _lbl=${_kv#*=}
      ck "runner_label '$_lbl' (${_kv%%=*}) is a label of an online runner" \
         "$(printf '%s\n' "$RUNNERS" | grep -qx "$_lbl" && echo yes || echo no)" "yes"
    done
  else
    echo "  skip runner_label existence check (gh unavailable or unauthenticated)"
  fi
fi

echo "--- $pass passed, $fail failed"
[ "$fail" -eq 0 ]
