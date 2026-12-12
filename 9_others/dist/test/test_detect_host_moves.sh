#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_detect_host_moves.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# Tester for cloud-ship-detect-host-moves.sh (#2071) AND its wiring in ship.yml's Detect.
# A push that moves a service (deploy.host gcp-proxy -> oci-apps) reaches Detect before gen-configs
# has refreshed build-gha.json. The matrix must still name the NEW vm, never the old one.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
S="$ROOT/1_cicd/src/scripts/cloud-ship-detect-host-moves.sh"
Y="$ROOT/1_cicd/src/cicd/ship.yml"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
P=0; F=0
ck() { if [ "$2" = "$3" ]; then P=$((P+1)); echo "  ok   $1"; else F=$((F+1)); echo "  FAIL $1 (got '$2', want '$3')"; fi; }

# Stale map, as the detect checkout carries it before gen-configs: moved svc on its OLD vm.
cat > "$T/gha.json" <<'J'
{"vms":{"gcp-proxy":{"wg_ip":"10.0.0.1"},"oci-apps":{"wg_ip":"10.0.0.6"}},
 "services":{"redis":{"dir":"infra-db_redis","vm":"gcp-proxy","has_docker":true},
             "caddy":{"dir":"bb-sec_caddy","vm":"gcp-proxy","has_docker":true},
             "ghost":{"dir":"infra-ghost","vm":"gcp-proxy","has_docker":true},
             "nobj":{"dir":"infra-nobuild","vm":"gcp-proxy","has_docker":true}}}
J
mkdir -p "$T/a/infra-db_redis" "$T/a/bb-sec_caddy" "$T/a/infra-ghost" "$T/a/infra-nobuild"
echo '{"deploy":{"host":"oci-apps","retired_hosts":["gcp-proxy"]}}' > "$T/a/infra-db_redis/build.json"
echo '{"deploy":{"host":"gcp-proxy"}}' > "$T/a/bb-sec_caddy/build.json"
echo '{"deploy":{"host":"nowhere"}}' > "$T/a/infra-ghost/build.json"
vm() { jq -r --arg k "$2" '.services[$k].vm' <<<"$1"; }

out=$(bash "$S" "$T/gha.json" "$T/a" "infra-db_redis" 2>/dev/null)
ck "moved service takes pushed deploy.host"            "$(vm "$out" redis)" "oci-apps"
ck "unchanged service is not touched"                  "$(vm "$out" caddy)" "gcp-proxy"
out=$(bash "$S" "$T/gha.json" "$T/a" "bb-sec_caddy" 2>/dev/null)
ck "same host stays"                                   "$(vm "$out" caddy)" "gcp-proxy"
ck "dir not in the changed list keeps stale vm"        "$(vm "$out" redis)" "gcp-proxy"
out=$(bash "$S" "$T/gha.json" "$T/a" "infra-ghost" 2>/dev/null)
ck "host unknown to .vms is not applied"               "$(vm "$out" ghost)" "gcp-proxy"
out=$(bash "$S" "$T/gha.json" "$T/a" "infra-nobuild" 2>/dev/null)
ck "dir without build.json is left alone"              "$(vm "$out" nobj)" "gcp-proxy"
out=$(bash "$S" "$T/gha.json" "$T/a" "" 2>/dev/null)
ck "no changed dirs: map unchanged"                    "$(jq -S . <<<"$out")" "$(jq -S . "$T/gha.json")"

# End to end through the SAME matrix jq ship.yml uses: the moved service must produce an oci-apps entry.
out=$(bash "$S" "$T/gha.json" "$T/a" "infra-db_redis" 2>/dev/null)
m=$(jq -c --arg changed "infra-db_redis" '($changed|split(" ")) as $cl | .services|to_entries|group_by(.value.vm)
    | map({vm:.[0].value.vm, changed:([.[]|.value.dir] as $a|[$cl[]|select(. as $d|$a|any(.==$d))]|join(" "))})
    | map(select(.changed|length>0))|map(.vm)|join(",")' <<<"$out")
ck "matrix for the move names the new vm only"         "$m" '"oci-apps"'

# Wiring: ship.yml Detect must call the script on the resolved map before the matrix is built.
grep -q 'cloud-ship-detect-host-moves.sh' "$Y"; ck "ship.yml Detect calls the script" "$?" "0"
a=$(grep -n 'cloud-ship-detect-host-moves.sh' "$Y" | head -1 | cut -d: -f1); b=$(grep -n 'MATRIX_JSON=\$(jq' "$Y" | head -1 | cut -d: -f1)
[ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]; ck "script runs before the matrix jq" "$?" "0"
echo "test_detect_host_moves: $P passed, $F failed"
[ "$F" -eq 0 ]
