#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_ship_runner_not_self.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2166 step 4: a Deploy leg that ships infra-bld_gha-runner (or everything) must NOT run on the self-hosted ship runners: the deploy
# recreates the runner containers, including the one executing it. Takes the real runner_label expression out of ship.yml (detect's
# matrix jq) and evaluates it: runner_label is "" for a leg that contains the runner dir or ships everything, the VM's label otherwise.
# Mutation: without the exclusion the runner leg would get the self-hosted label.
set -u
ROOT="$(cd "$(dirname "$0")" && pwd)"
while [ ! -f "$ROOT/mesh.json" ] && [ "$ROOT" != "/" ]; do ROOT="$(dirname "$ROOT")"; done
command -v jq >/dev/null || { echo "needs jq"; exit 1; }
pass=0; fail=0
ck() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "  ok   $1"; else fail=$((fail+1)); echo "  FAIL $1 (want '$3', got '$2')"; fi; }
EXPR="$(python3 -I - "$ROOT/1_cicd/src/cicd/ship.yml" <<'PY'
import re, sys
s = open(sys.argv[1]).read()
m = re.search(r'runner_label: (\(if .*? end\)), deploy_group', s)
print(m.group(1) if m else "")
PY
)"
ck "the runner_label expression is in ship.yml" "$([ -n "$EXPR" ] && echo yes)" yes
ev() { jq -n -c --arg v "$1" --arg ch "$2" --argjson m '{"oci-apps":"oci-apps-ship","oci-mail":"oci-apps-ship"}' "{vm: \$v, changed: \$ch} | . as \$x | (\$m) as \$runner_label_map | $EXPR" | tr -d '"'; }
ck "a leg that ships the runner is hosted" "$(ev oci-apps "infra-ops_x infra-bld_gha-runner")" ""
ck "the runner alone is hosted" "$(ev oci-apps "infra-bld_gha-runner")" ""
ck "a full leg (changed empty) is hosted" "$(ev oci-apps "")" ""
ck "another service on oci-apps uses the ship runners" "$(ev oci-apps "infra-ops_agents-tmp-reaper")" "oci-apps-ship"
ck "oci-mail services use the ship runners" "$(ev oci-mail "user-comm_mail-puller")" "oci-apps-ship"
# mutation: the label without the exclusion
MUT='($runner_label_map[.vm] // "")'
ck "mutation: without the exclusion the runner leg is self-hosted" "$(jq -n -c --arg v oci-apps --arg ch infra-bld_gha-runner --argjson m '{"oci-apps":"oci-apps-ship"}' "{vm: \$v, changed: \$ch} | (\$m) as \$runner_label_map | $MUT" | tr -d '"')" "oci-apps-ship"
echo "ship-runner-not-self: passed $pass, failed $fail"; [ "$fail" -eq 0 ]
