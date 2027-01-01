#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/github-secrets-sync.test.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2220 github-secrets-sync.py (the logic of github-secrets-sync.yml): plan s4 and tests s11 of cloud-me-pvt-tasks
# 4___ASSETS___/2220/plan.md. No network, no GitHub, no real sops (a stub on PATH), no value printed.
#   schema-1     today's declaration plans exactly its bindings, and checks out exactly its sops files
#   fleet        "@fleet_repos" expands to one binding per listed repo; a duplicate or a missing list is RED
#   inert        inert_until_source: skipped (notice, exit 0, no API, no PyNaCl) while the file is absent, applied once it exists
#   red          once the source exists, a sops file that does not decrypt is RED (the inert flag never swallows a failure)
#   switch       decl:fleet_signals renders off | on | a,b ; a bad event name is RED
#   newline      a sops value loses its trailing newline (documented; fleet-signal.sh writes keys back with printf '%s\n')
#   workflow     the generated workflow runs this script (paths, plan, apply) and no inline copy of the old logic
set -uo pipefail
# #2517 parity: the declaration keeps naming Shared/; the vault is laid out as Shared/ and again as Secrets/.
if [ -z "${SD:-}" ]; then rc=0; for d in Shared Secrets; do echo "== vault dir $d/"; SD=$d bash "$0" || rc=1; done; exit $rc; fi
export PYTHONDONTWRITEBYTECODE=1   # importing the script must not leave a __pycache__ in the tree
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
PY="$ROOT/1_cicd/src/scripts/github-secrets-sync.py"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
bad=0
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; bad=$((bad+1)); fi; }
decl() { python3 -c "import json,sys; json.dump(json.loads(sys.argv[2]), open(sys.argv[1], 'w'))" "$T/$2" "$1"; }
mkdir -p "$T/vault/$SD/others/A0_keys" "$T/bin"
printf '#!/bin/sh\n[ -n "$STUB_SOPS_OUT" ] || exit 1\nprintf "%%s\\n" "$STUB_SOPS_OUT"\n' > "$T/bin/sops"; chmod +x "$T/bin/sops"

decl '{"_doc":"d","schema_version":1,"reconciler_token":"TOK","bindings":[
  {"repo":"o/vault","name":"SOPS_AGE_KEY","from":"ci:SOPS_AGE_KEY","why":"w"},
  {"repo":"o/configs","name":"ED25519_SIGNING_KEY","from":"sops:Shared/others/A0_keys/buro.sops.yaml#ED25519_SIGNING_KEY","why":"w"}]}' v1.json
chk "schema-1: plans exactly its bindings" '[ "$(python3 "$PY" plan "$T/v1.json" "$T/vault" | python3 -c "import json,sys; print(\" \".join(r[\"repo\"]+\":\"+r[\"name\"]+\":\"+r[\"state\"] for r in map(json.loads, sys.stdin)))")" = "o/vault:SOPS_AGE_KEY:apply o/configs:ED25519_SIGNING_KEY:apply" ]'
chk "schema-1: checks out exactly its sops files" '[ "$(python3 "$PY" paths "$T/v1.json")" = "$(printf "%s %s" Secrets/others/A0_keys/buro.sops.yaml Shared/others/A0_keys/buro.sops.yaml)" ]'

K='"from":"sops:Shared/others/A0_keys/fleet-ssh.sops.yaml#FLEET_SSH_KEY","inert_until_source":"Shared/others/A0_keys/fleet-ssh.sops.yaml"'
decl '{"_doc":"d","schema_version":2,"reconciler_token":"TOK","fleet_repos":["o/a","o/b","o/c"],"fleet_signals":{"enabled":false,"events":[]},"bindings":[
  {"repo":"@fleet_repos","name":"FLEET_SSH_KEY",'"$K"',"why":"w"},
  {"repo":"@fleet_repos","name":"FLEET_SIGNALS","from":"decl:fleet_signals","inert_until_source":"Shared/others/A0_keys/fleet-ssh.sops.yaml","why":"w"}]}' v2.json
chk "fleet: one binding per listed repo" '[ "$(python3 "$PY" plan "$T/v2.json" "$T/vault" | python3 -c "import json,sys; print(\" \".join(r[\"repo\"]+\":\"+r[\"name\"] for r in map(json.loads, sys.stdin)))")" = "o/a:FLEET_SSH_KEY o/b:FLEET_SSH_KEY o/c:FLEET_SSH_KEY o/a:FLEET_SIGNALS o/b:FLEET_SIGNALS o/c:FLEET_SIGNALS" ]'
chk "fleet: the inert source is checked out" '[ "$(python3 "$PY" paths "$T/v2.json")" = "$(printf "%s %s" Secrets/others/A0_keys/fleet-ssh.sops.yaml Shared/others/A0_keys/fleet-ssh.sops.yaml)" ]'
decl '{"schema_version":2,"reconciler_token":"TOK","fleet_repos":["o/a"],"bindings":[{"repo":"@fleet_repos","name":"X","from":"ci:X","why":"w"},{"repo":"o/a","name":"X","from":"ci:X","why":"w"}]}' dup.json
chk "fleet: a secret declared twice for one repo is RED" '! python3 "$PY" plan "$T/dup.json" "$T/vault" >/dev/null'
decl '{"schema_version":2,"reconciler_token":"TOK","bindings":[{"repo":"@fleet_repos","name":"X","from":"ci:X","why":"w"}]}' nolist.json
chk "fleet: @fleet_repos without a fleet_repos list is RED" '! python3 "$PY" plan "$T/nolist.json" "$T/vault" >/dev/null'
decl '{"schema_version":3,"reconciler_token":"TOK","bindings":[]}' v3.json
chk "schema: an unknown schema_version is RED" '! python3 "$PY" plan "$T/v3.json" "$T/vault" >/dev/null'

chk "inert: every row inert while the key is not minted" '[ "$(python3 "$PY" plan "$T/v2.json" "$T/vault" | grep -c "\"state\": \"inert\"")" = 6 ]'
out="$(PATH="$T/bin:$PATH" SRC_TOK=fixture-token python3 "$PY" apply "$T/v2.json" "$T/vault" 2>&1)"; rc=$?
chk "inert: apply is green, notices only, no write attempted" '[ $rc = 0 ] && [ "$(grep -c "^::notice::o/[abc] FLEET_S[A-Z_]*: inert until Shared/others/A0_keys/fleet-ssh.sops.yaml exists" <<<"$out")" = 6 ] && ! grep -q "created\|updated\|::error::" <<<"$out"'
: > "$T/vault/$SD/others/A0_keys/fleet-ssh.sops.yaml"
chk "inert: applied once the file exists" '[ "$(python3 "$PY" plan "$T/v2.json" "$T/vault" | grep -c "\"state\": \"apply\"")" = 6 ]'
# only the key binding here: the switch binding would reach the API, which a unit test never calls
decl '{"_doc":"d","schema_version":2,"reconciler_token":"TOK","fleet_repos":["o/a","o/b","o/c"],"bindings":[{"repo":"@fleet_repos","name":"FLEET_SSH_KEY",'"$K"',"why":"w"}]}' v2key.json
out="$(PATH="$T/bin:$PATH" STUB_SOPS_OUT= SRC_TOK=fixture-token python3 "$PY" apply "$T/v2key.json" "$T/vault" 2>&1)"; rc=$?
chk "red: the file exists but does not decrypt: RED for every fleet repo" '[ $rc = 1 ] && ! grep -q Traceback <<<"$out" && [ "$(grep -c "^::error::o/[abc] FLEET_SSH_KEY: sops file Shared/others/A0_keys/fleet-ssh.sops.yaml key FLEET_SSH_KEY did not decrypt" <<<"$out")" = 3 ]'
out="$(SRC_TOK= python3 "$PY" apply "$T/v2.json" "$T/vault" 2>&1)"; rc=$?
chk "red: no reconciler token is RED" '[ $rc != 0 ] && grep -q "reconciler token TOK is not set" <<<"$out"'

sw() { python3 -c "import importlib.util,sys; s=importlib.util.spec_from_file_location('g', sys.argv[1]); m=importlib.util.module_from_spec(s); s.loader.exec_module(m); print(m.signals_value({'fleet_signals': $1}))" "$PY"; }
chk "switch: disabled is off" '[ "$(sw "{\"enabled\": False, \"events\": [\"a\"]}")" = off ]'
chk "switch: enabled without a list is on" '[ "$(sw "{\"enabled\": True, \"events\": []}")" = on ]'
chk "switch: enabled with a list is the list" '[ "$(sw "{\"enabled\": True, \"events\": [\"cloud-web-refresh\", \"webapps-bump\"]}")" = cloud-web-refresh,webapps-bump ]'
chk "switch: a bad event name is RED" '! sw "{\"enabled\": True, \"events\": [\"Bad Event\"]}" >/dev/null 2>&1'
chk "switch: missing block is off" '[ "$(python3 -c "import importlib.util,sys; s=importlib.util.spec_from_file_location(\"g\", sys.argv[1]); m=importlib.util.module_from_spec(s); s.loader.exec_module(m); print(m.signals_value({}))" "$PY")" = off ]'

chk "newline: the sops value loses its trailing newline" '[ "$(PATH="$T/bin:$PATH" STUB_SOPS_OUT=line1 python3 -c "import importlib.util,sys; s=importlib.util.spec_from_file_location(\"g\", sys.argv[1]); m=importlib.util.module_from_spec(s); s.loader.exec_module(m); v,e=m.value_of({\"from\":\"sops:x#K\"}, {}, sys.argv[2], {}); print(repr(v), e)" "$PY" "$T/vault")" = "'"'"'line1'"'"' None" ]'

W="$ROOT/1_cicd/src/cicd/github-secrets-sync.yml"
chk "workflow: runs the script for paths, plan and apply" 'grep -q "github-secrets-sync.py paths " "$W" && grep -q "github-secrets-sync.py plan " "$W" && grep -q "github-secrets-sync.py apply " "$W"'
chk "workflow: no inline copy of the old apply logic" '! grep -q "SealedBox\|<<'"'"'PY'"'"'" "$W"'

[ "$bad" -eq 0 ] && echo "github-secrets-sync.test: all green" || { echo "github-secrets-sync.test: $bad FAILED"; exit 1; }
