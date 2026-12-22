#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/scripts/cloud-cf-zt-warp-enrol.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# ╔════════════════════════════════════════════════════════════════════╗
# ║ #2009 owner-only WARP device enrolment (Cloudflare One)            ║
# ║                                                                    ║
# ║ The enrolment rule lives on the Cloudflare-managed Access app of   ║
# ║ type "warp" (<auth_domain>/warp). The v4 terraform provider cannot ║
# ║ import that app (plan runs 51162357857, 51173103840), so the rule  ║
# ║ is declared in terraform.json .zero_trust.device_mesh.enrolment_app║
# ║ and handled by the zero-trust pilot through the Access API:        ║
# ║ drift asserts it, a gated apply sets it once.                      ║
# ║                                                                    ║
# ║ Pure functions over a saved GET /access/apps/<id> response, so the ║
# ║ test feeds fixtures (9_others/test/test_zt_device_mesh_2009.sh).   ║
# ║   check <app.json> <owner_policy_id>  exit 0 iff policies == owner ║
# ║   show  <app.json>                    current policies (id, name)  ║
# ║   body  <app.json> <owner_policy_id>  PUT body with policies=owner ║
# ╚════════════════════════════════════════════════════════════════════╝
set -euo pipefail
MODE="${1:?mode: check|show|body}"; APP="${2:?app json file}"; OWNER="${3:-}"
case "$MODE" in
  check)
    [ -n "$OWNER" ] || { echo "check needs the owner policy id" >&2; exit 2; }
    jq -e --arg o "$OWNER" '(.result // .) as $a | ($a.type == "warp") and ([$a.policies[]? | (.id? // .)] == [$o])' "$APP" >/dev/null ;;
  show)
    jq -c '[(.result // .).policies[]? | {id: (.id? // .), name: (.name? // null)}]' "$APP" ;;
  body)
    [ -n "$OWNER" ] || { echo "body needs the owner policy id" >&2; exit 2; }
    jq -c --arg o "$OWNER" '(.result // .) | {type, name, domain, session_duration, allowed_idps, auto_redirect_to_identity, policies: [$o]} | with_entries(select(.value != null))' "$APP" ;;
  *) echo "usage: $0 check|show|body <app.json> [owner_policy_id]" >&2; exit 2 ;;
esac
