#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_gcp_proxy_machine_size.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #1989: the gcp-proxy hub is an e2-small (the 1 GB e2-micro ran out of memory and the hub was unreachable for
# a day; resize pre-approved 2026-11-30). The size is declared once in c_vps/vps_gcloud/src/terraform.json, the
# provider must be allowed to stop/resize/start in place, and config.json's specs must agree. Mutation-proven.
# Usage: bash 9_others/test/test_gcp_proxy_machine_size.sh
set -eu
ROOT="$(cd "$(dirname "$0")" && pwd)"
while [ ! -f "$ROOT/c_vps/vps_gcloud/src/terraform.json" ] && [ "$ROOT" != "/" ]; do ROOT="$(dirname "$ROOT")"; done
pass=0; fail=0
ck() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "  ok   $1"; else fail=$((fail+1)); echo "  FAIL $1 (want '$3', got '$2')"; fi; }
verdict() { python3 -I - "$1" "$2" "$3" <<'PY'
import sys, json, re
tf, main, cfg = (open(p).read() for p in sys.argv[1:4])
inst = next(i for i in json.loads(tf)["instances"] if i["name"] == "gcp-proxy")
c = json.loads(cfg)
vm = next(v for v in c["vms"].values() if v.get("ssh_alias") == "gcp-proxy" or v.get("gcloud_instance") == "gcp-proxy")
ok = (inst["machine_type"] == "e2-small" and vm["specs"]["shape"] == "e2-small" and vm["specs"]["ram_gb"] == 2
      and re.search(r"allow_stopping_for_update\s*=\s*true", main) is not None)
print("yes" if ok else "no")
PY
}
TF="$ROOT/c_vps/vps_gcloud/src/terraform.json"; MAIN="$ROOT/c_vps/vps_gcloud/src/main.tf"; CFG="$ROOT/config.json"
ck "gcp-proxy is e2-small in terraform.json + config.json and the resize is allowed in place" "$(verdict "$TF" "$MAIN" "$CFG")" yes
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
sed 's/"machine_type": "e2-small"/"machine_type": "e2-micro"/' "$TF" > "$T/tf.json"
ck "mutation: machine_type back to e2-micro is caught" "$(verdict "$T/tf.json" "$MAIN" "$CFG")" no
sed 's/allow_stopping_for_update = true/allow_stopping_for_update = false/' "$MAIN" > "$T/main.tf"
ck "mutation: resize not allowed in place is caught" "$(verdict "$TF" "$T/main.tf" "$CFG")" no
sed 's/"shape": "e2-small"/"shape": "e2-micro"/' "$CFG" > "$T/cfg.json"
ck "mutation: config.json shape drift is caught" "$(verdict "$TF" "$MAIN" "$T/cfg.json")" no
echo "  passed $pass, failed $fail"
[ "$pass" -gt 0 ] && [ "$fail" -eq 0 ]
