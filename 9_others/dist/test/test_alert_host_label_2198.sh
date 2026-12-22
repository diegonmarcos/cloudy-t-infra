#!/bin/sh

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_alert_host_label_2198.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2198: every host alert producer labels a host with its DECLARED peer id (vmName = the mesh peer, the c3-infra-host-<peer> channel),
# never the OS hostname (arm-server-1, web-server, ...). Routing parity: the label of each producer is a declared peer.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"
[ -d "$ROOT/b_infra" ] || ROOT="$(cd "$ROOT/.." && pwd)"
M="$ROOT/b_infra/_shared/vm-pilot/src/modules"
fail=0; ok(){ echo "  ok   $1"; }; bad(){ echo "  FAIL $1"; fail=1; }
labels_by_peer() { # $1 = modules dir
  for f in agents/health-agent.nix protection/load-shedder.nix protection/tier1-apps.nix; do
    grep -q 'VM="${vmName}"' "$1/$f" || echo "$f does not label with the declared peer id"
    grep -qE 'VM=\$\(hostname' "$1/$f" && echo "$f labels with the OS hostname"
  done
  grep -qE 'Title: \$\(hostname' "$1/protection/watchdog.nix" && echo "protection/watchdog.nix titles with the OS hostname"
  grep -q 'Environment=VM=${vmName}' "$1/agents/journal-ntfy.nix" || echo "journal-ntfy unit passes no peer id"
  grep -q 'Environment=VM=${vmName}' "$1/protection/watchdog.nix" || echo "watchdog-petter unit passes no peer id"
  grep -q '^VM=${VM:-' "$1/scripts/journal-ntfy.sh" || echo "journal-ntfy.sh ignores the unit's peer id"
  grep -q '^HOSTNAME=${VM:-' "$1/protection/watchdog-petter.sh" || echo "watchdog-petter.sh ignores the unit's peer id"
  grep -q 'import ./agents/journal-ntfy.nix { inherit vmName; }' "$1/default.nix" || echo "default.nix gives journal-ntfy no vmName"
}
out=$(labels_by_peer "$M"); [ -z "$out" ] && ok "every producer labels by the declared peer id" || bad "$out"
# parity: every VM's declared pilot is one of the peers the fleet declares, and vault backup alerts default to such a peer
for d in "$ROOT"/b_infra/nixhm-sudo-*; do
  vm=${d##*nixhm-sudo-}
  jq -e --arg v "$vm" '.entries[] | select(.id == $v)' "$ROOT/mesh.json" >/dev/null 2>&1 && ok "$vm is a declared mesh peer" || bad "$vm is not a mesh peer of mesh.json"
done
# the journal publisher run with the unit's environment uses it
got=$(VM=oci-apps sh -c "$(grep '^VM=' "$M/scripts/journal-ntfy.sh"); printf %s \"\$VM\"")
[ "$got" = oci-apps ] && ok "journal-ntfy takes the unit's peer id" || bad "journal-ntfy label: $got"
T=$(mktemp -d); cp -r "$M/." "$T"; sed -i 's/VM="${vmName}"  # #2198 declared peer id/VM=$(hostname -s)/' "$T/protection/load-shedder.nix"
[ -n "$(labels_by_peer "$T")" ] && ok "mutation: a hostname label is caught" || bad "mutant not caught"
rm -rf "$T"
[ "$fail" = 0 ] && { echo PASS; exit 0; }
echo FAILED; exit 1
