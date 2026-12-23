#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_zt_device_mesh_2009.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2009: the Cloudflare One device mesh (c_vps/ba-clo_cloudflare/src/zero-trust-device-mesh.tf) is ADDITIVE.
# Rules:
#  1. the account's default WARP profile, its split-tunnel excludes and the default fallback domains are
#     byte-for-byte what was adopted (pinned at dfd9a5243): the new profile never edits them;
#  2. every device-mesh resource is counted by local.zt_dm_n, which is 0 unless the declaration is
#     enabled or a plan previews it (var.zt_device_mesh default ""), and warp-routing on zt_fleet is gated
#     the same way, so ship-terraform (defaults) changes nothing while it is off;
#  3. the new split tunnel and fallback list are bound to the new profile (policy_id) in include mode;
#  4. the pilot refuses mode=apply with the preview flag while the declaration is disabled, except the one
#     confirmed first apply (device_mesh_confirm=2009), which asserts 0 destroy on the full plan before
#     applying and flips device_mesh.enabled in the same commit as the state, only after a successful apply;
#  5. owner-only enrolment is not a terraform import (the v4 provider cannot import the warp app): the pilot
#     reports it in plan, asserts it in drift and sets it only from apply, all gated on the declaration;
#  6. the enrolment check (1_cicd/src/scripts/cloud-cf-zt-warp-enrol.sh) is green only when the warp app's
#     policies are exactly the owner policy, so drift goes red on any other set (fixtures below).
# Each rule is proven by a mutation of a copy.
set -eu
ROOT="$(cd "$(dirname "$0")" && pwd)"
while [ ! -d "$ROOT/c_vps/ba-clo_cloudflare/src" ] && [ "$ROOT" != "/" ]; do ROOT="$(dirname "$ROOT")"; done
SRC="$ROOT/c_vps/ba-clo_cloudflare/src"; PILOT="$ROOT/1_cicd/src/scripts/cloud-cf-zero-trust-pilot.sh"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
pass=0; fail=0
ok() { pass=$((pass+1)); echo "  ok   $1"; }
bad() { fail=$((fail+1)); echo "  FAIL $1"; }

rules() { python3 -I - "$1" <<'PY'
import hashlib, json, re, sys, os
d = sys.argv[1]
rd = lambda f: open(os.path.join(d, f)).read()
ad, dm, zt, tfj, pilot = rd("zero-trust-adopted.tf"), rd("zero-trust-device-mesh.tf"), rd("zero-trust.tf"), json.loads(rd("terraform.json")), rd("pilot.sh")
out = []
def block(src, name):
    m = re.search(r'resource "[a-z_]+" "%s" \{.*?\n\}\n' % name, src, re.S)
    return m.group(0) if m else ""
h = lambda x: hashlib.sha256(x.encode()).hexdigest()
a = tfj["zero_trust"]["adopted"]
if (h(block(ad, "zt_warp_default")) == "2a7ae564996798111111e51272ceb1e8277b97a382d517de1398fce81480b201"
    and h(block(ad, "zt_warp_exclude")) == "f294f0c153d50e2eec9b6f93478ab92e27fa9b94e89cae0604d2eed07f1dd788"
    and h(json.dumps(a["warp_split_exclude"])) == "be5bee270768207317b03aeb13e0859e2b7265ba405d650eddf671f0571ca5a5"
    and h(json.dumps(a["fallback_domains"])) == "1d2e1b04f7e0a0c3c2c30fdbe42b972f9f86be318e731e5f4ae39bae7f995391"
    and not re.search(r'^[^#\n]*zt_warp_(default|exclude)', dm, re.M)):
    out.append("default-untouched")
res = re.findall(r'^(resource|data) "[a-z_]+" "(zt_dm_[a-z_]+)" \{\n\s*(count|for_each)\s*=\s*([^\n]+)', dm, re.M)
names = re.findall(r'^(?:resource|data) "[a-z_]+" "(zt_dm_[a-z_]+)"', dm, re.M)
gate = re.search(r'zt_dm_n\s*=\s*\(local\.zt_n == 1 && \(try\(local\.zt_dm\.enabled, false\) \|\| var\.zt_device_mesh == "true"\)\) \? 1 : 0', dm)
vdef = re.search(r'variable "zt_device_mesh" \{\s*type\s*=\s*string\s*default\s*=\s*""\s*\}', dm)
wr = re.search(r'dynamic "warp_routing" \{\s*for_each = local\.zt_dm_n == 1 \? \[1\] : \[\]', zt)
if gate and vdef and wr and names and len(res) == len(names) and all("zt_dm_n" in r[3] for r in res): out.append("gated")
st, fb = block(dm, "zt_dm_include"), block(dm, "zt_dm_fallback")
if ('policy_id  = cloudflare_zero_trust_device_profiles.zt_dm_owner[0].id' in st and 'mode       = "include"' in st
    and 'policy_id  = cloudflare_zero_trust_device_profiles.zt_dm_owner[0].id' in fb): out.append("bound-to-new-profile")
da = pilot[pilot.find("do_apply() {"):pilot.find("\ndo_verify() {")]
if (re.search(r'if \[ "\$\{ZT_DEVICE_MESH:-false\}" = "true" \] && ! dm_enabled; then\n\s*if \[ "\$\{ZT_DEVICE_MESH_CONFIRM:-\}" = "2009" \]; then DM_FIRST_APPLY=1;[^\n]*\n\s*else echo "REFUSING[^\n]*"; return 1; fi', da)
    and da.find("REFUSING: device_mesh=true") < da.find("tf_prepare")
    and re.search(r'select\(\.change\.actions \| index\("delete"\)\)', da)
    and re.search(r'if \[ -n "\$DESTROYS" \]; then echo "REFUSING[^\n]*"; tf_cleanup; return 1; fi', da)
    and da.find("DESTROYS=") < da.find("terraform apply ")
    and re.search(r'if \[ "\$DM_FIRST_APPLY" = 1 \] && \[ "\$APPLY_RC" -eq 0 \]; then', da)
    and '"$TF_DIR/terraform.tfstate.enc" "$TF_DIR/.terraform.lock.hcl" "${DM_PATHS[@]}"' in da):
    out.append("apply-refused")
if ('import {' not in dm and "zt_dm_warp" not in dm
    and re.search(r'^\s*enrol_drift\n\s*tf_cleanup\n\s*\[ "\$DRIFT" -eq 0 \]', pilot, re.M)
    and "plan)   do_probe; do_plan; enrol_report; tf_cleanup ;;" in pilot
    and "apply)  do_apply && do_enrol ;;" in pilot
    and re.search(r'do_enrol\(\) \{[^\n]*\n\s*dm_enabled \|\| \{', pilot)
    and re.search(r'enrol_drift\(\) \{[^\n]*\n\s*dm_enabled \|\| \{', pilot)
    and tfj["zero_trust"]["device_mesh"]["enrolment_app"].get("policies") == ["zt_owner"]):
    out.append("enrolment-via-api")
print(" ".join(out))
PY
}
prep() { mkdir -p "$TMP/c"; cp "$SRC"/zero-trust-adopted.tf "$SRC"/zero-trust-device-mesh.tf "$SRC"/zero-trust.tf "$SRC"/terraform.json "$TMP/c/"; cp "$PILOT" "$TMP/c/pilot.sh"; }
WANT="default-untouched gated bound-to-new-profile apply-refused enrolment-via-api"
prep; got="$(rules "$TMP/c")"
[ "$got" = "$WANT" ] && ok "real sources: $WANT" || bad "real sources: want '$WANT', got '$got'"

mut() { # name, file, python expression on s, token that must disappear
  prep
  python3 -I - "$TMP/c/$2" "$3" <<'PY'
import sys
p, code = sys.argv[1:3]
s = open(p).read(); n = eval(code, {"s": s})
assert n != s, "mutation changed nothing"
open(p, "w").write(n)
PY
  g="$(rules "$TMP/c")"
  case " $g " in *" $4 "*) bad "mutation '$1' not caught ($4 still holds)";; *) ok "mutation RED: $1";; esac
}
mut "default profile switched to include" zero-trust-adopted.tf 's.replace("mode       = \"exclude\"", "mode       = \"include\"")' default-untouched
mut "an exclude dropped from the default list" terraform.json 's.replace("\"100.64.0.0/10\",", "", 1)' default-untouched
mut "device mesh on without a decision (var default true)" zero-trust-device-mesh.tf 's.replace("default = \"\"", "default = \"true\"", 1)' gated
mut "a resource outside the gate" zero-trust-device-mesh.tf 's.replace("count      = local.zt_dm_n\n  account_id = local.config.account_id\n  policy_id  = cloudflare_zero_trust_device_profiles.zt_dm_owner[0].id\n  mode", "count      = 1\n  account_id = local.config.account_id\n  policy_id  = cloudflare_zero_trust_device_profiles.zt_dm_owner[0].id\n  mode", 1)' gated
mut "warp-routing always on" zero-trust.tf 's.replace("for_each = local.zt_dm_n == 1 ? [1] : []", "for_each = [1]")' gated
mut "split tunnel lands on the default profile" zero-trust-device-mesh.tf 's.replace("  policy_id  = cloudflare_zero_trust_device_profiles.zt_dm_owner[0].id\n  mode       = \"include\"", "  mode       = \"include\"", 1)' bound-to-new-profile
mut "pilot applies a preview without the confirmation" pilot.sh 's.replace("= \"2009\" ]; then DM_FIRST_APPLY=1;", "!= \"\" ]; then DM_FIRST_APPLY=1;")' apply-refused
mut "destroys no longer refused" pilot.sh 's.replace("if [ -n \"$DESTROYS\" ]; then echo \"REFUSING", "if false; then echo \"REFUSING")' apply-refused
mut "enabled flipped even after a failed apply" pilot.sh 's.replace("[ \"$DM_FIRST_APPLY\" = 1 ] && [ \"$APPLY_RC\" -eq 0 ]; then", "[ \"$DM_FIRST_APPLY\" = 1 ]; then")' apply-refused
mut "flip not committed with the state" pilot.sh 's.replace("\"$TF_DIR/.terraform.lock.hcl\" \"${DM_PATHS[@]}\"", "\"$TF_DIR/.terraform.lock.hcl\"")' apply-refused
mut "drift no longer asserts the enrolment" pilot.sh 's.replace("  enrol_drift\n  tf_cleanup\n  [ \"$DRIFT\" -eq 0 ]", "  tf_cleanup\n  [ \"$DRIFT\" -eq 0 ]")' enrolment-via-api
mut "enrolment set even while disabled" pilot.sh 's.replace("do_enrol() { # apply: set the declared enrolment rule once (only when device_mesh is enabled in code)\n  dm_enabled || {", "do_enrol() { # apply: set the declared enrolment rule once (only when device_mesh is enabled in code)\n  true || {")' enrolment-via-api
mut "warp app back as a terraform import" zero-trust-device-mesh.tf 's + "\nimport {\n  to = cloudflare_zero_trust_access_application.zt_dm_warp[0]\n  id = \"x\"\n}\n"' enrolment-via-api

# Rule 6: the drift check on fixtures (a saved GET /access/apps/<id> body).
ENROL="$ROOT/1_cicd/src/scripts/cloud-cf-zt-warp-enrol.sh"
fx() { printf '%s' "$1" > "$TMP/app.json"; }
fx '{"success":true,"result":{"id":"a","type":"warp","name":"Warp Login App","policies":[{"id":"OWNER","name":"zt owner (human SSO)"}]}}'
bash "$ENROL" check "$TMP/app.json" OWNER && ok "check: owner-only policy set is green" || bad "check: owner-only set is red"
fx '{"success":true,"result":{"id":"a","type":"warp","policies":[{"id":"OWNER"},{"id":"EVERYONE"}]}}'
bash "$ENROL" check "$TMP/app.json" OWNER && bad "check: owner + another policy passed" || ok "check RED: owner plus another policy"
fx '{"success":true,"result":{"id":"a","type":"warp","policies":[{"id":"EMAILS"}]}}'
bash "$ENROL" check "$TMP/app.json" OWNER && bad "check: a foreign policy passed" || ok "check RED: a different policy"
fx '{"success":true,"result":{"id":"a","type":"warp","policies":[]}}'
bash "$ENROL" check "$TMP/app.json" OWNER && bad "check: no policy passed" || ok "check RED: no policy"
fx '{"success":true,"result":{"id":"a","type":"self_hosted","policies":[{"id":"OWNER"}]}}'
bash "$ENROL" check "$TMP/app.json" OWNER && bad "check: a non-warp app passed" || ok "check RED: not the warp app"
fx '{"success":true,"result":{"id":"a","type":"warp","name":"Warp Login App","session_duration":"24h","allowed_idps":["i"],"policies":[{"id":"E"}],"aud":"x"}}'
[ "$(bash "$ENROL" body "$TMP/app.json" OWNER)" = '{"type":"warp","name":"Warp Login App","session_duration":"24h","allowed_idps":["i"],"policies":["OWNER"]}' ] \
  && ok "body: keeps the app, sets policies=[owner], drops read-only fields" || bad "body: unexpected PUT body"

echo "zt device mesh guard: $pass ok, $fail failed"
[ "$fail" -eq 0 ]
