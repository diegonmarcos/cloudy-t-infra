#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_fleet_token_apply.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2170: tests 1_cicd/src/cicd/fleet-token-apply.yml, stage 2 of the agent-token distribution.
# The workflow's "Decrypt the token, edit ..." step is extracted from the YAML and RUN against stub age / sops / git /
# ssh-keyscan. The stub sops "encrypts" every value (base64), so a plaintext leak or a surviving old token shows up.
# Expected values are the fixtures' own; no real token or key is involved.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WF="$ROOT/1_cicd/src/cicd/fleet-token-apply.yml"
POLICY="$ROOT/9_others/agent-credential-policy.json"
[ -f "$WF" ] || { echo "::error::missing $WF"; exit 1; }
command -v jq >/dev/null || { echo "::error::jq is required"; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT INT TERM
pass=0; fail=0
ck() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "  ok   $1"; else fail=$((fail+1)); echo "  FAIL $1 (want '$3', got '$2')"; fi; }
OLD="classic-old-tok-2170"; NEW="github_pat_fleet-new-tok-2170"

# extract the run block of a step (10-space indent) by step name prefix
body() { awk -v n="$1" '
  index($0,"- name: " n)>0 {s=1; next}
  s==1 && /^ +run: \|/ {s=2; next}
  s==2 { if (substr($0,1,10)=="          " || $0=="") print substr($0,11); else exit }' "$WF"; }
EDIT="$(body "Decrypt the token")"
ck "0 the edit step body was found" "$(printf '%s' "$EDIT" | grep -c 'sops unset')" "1"

holders="$(awk '/^      HOLDERS:/{ $1=""; print }' "$WF" | sed 's/^ *//')"
ck "1 holders in the workflow == policy.holders (from the policy file)" "$(printf '%s\n' $holders | sort | paste -sd' ' -)" "$(jq -r '.holders | sort | join(" ")' "$POLICY")"
nh="$(printf '%s\n' $holders | grep -c .)"

mkdir -p "$T/stub"
cat > "$T/stub/age" <<'EOF'
#!/usr/bin/env bash
# age -d -i KEYFILE : prints the planned plaintext; fails when STUB_AGE_FAIL is set
[ -n "${STUB_AGE_FAIL:-}" ] && exit 1
cat >/dev/null; printf '%s' "$STUB_PLAIN"
EOF
cat > "$T/stub/sops" <<'EOF'
#!/usr/bin/env bash
case "$1" in --version) exit 0;; esac
rd() { tail -n +2 "$1"; }
wr() { { echo "sops: stub"; cat; } > "$1.new" && mv "$1.new" "$1"; }
case "$1" in
  filestatus) echo '{"encrypted":true}';;
  set) [ "$2" = "--value-stdin" ] || exit 2; f="$3"; idx="$4"
       v="$(cat | jq -r .)"; e="enc:$(printf '%s' "$v" | base64 -w0)"
       # fault injection: a sops that corrupts the value, or one that stores it in clear
       [ -n "${STUB_SOPS_CORRUPT:-}" ] && e="enc:$(printf 'wrong' | base64 -w0)"
       [ -n "${STUB_SOPS_PLAIN:-}" ] && e="$v"
       rd "$f" | jq --arg e "$e" ".$idx = \$e" | wr "$f";;
  unset) f="$2"; idx="$3"; rd "$f" | jq "del(.$idx)" | wr "$f";;
  -d) [ "$2" = "--extract" ] || exit 2; idx="$3"; f="$4"
      v="$(rd "$f" | jq -er ".$idx")" || exit 1
      case "$v" in enc:*) printf '%s' "${v#enc:}" | base64 -d;; *) printf '%s' "$v";; esac;;
  *) exit 2;;
esac
EOF
cat > "$T/stub/git" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_GIT_LOG"
case "$1" in
  clone) cp -r "$STUB_VAULT_FIXTURE" "${@: -1}";;
  diff) exit "${STUB_GIT_DIFF_RC:-1}";;
  *) exit 0;;
esac
EOF
printf '#!/bin/sh\nexit 0\n' > "$T/stub/ssh-keyscan"
chmod +x "$T/stub/"*

b64() { printf 'enc:%s' "$(printf '%s' "$1" | base64 -w0)"; }
n=0
# run <case> [VAR=val ...]: fresh fixture vault, runs the extracted step. Sets $out $rc $dir.
run() {
    local c="$1"; shift; local cred=1
    case " $* " in *" NOCRED=1 "*) cred=0;; esac
    dir="$T/$c"; mkdir -p "$dir/ws"; : > "$dir/git.log"
    for h in $holders; do
        mkdir -p "$dir/pvt/Linux-Containers/$h/src"
        o="$(jq -n --arg k "$(b64 other-$h)" --arg g "$(b64 $OLD)" '{OPENAI_API_KEY:$k, GH_TOKEN:$g}')"
        [ "$cred" = 1 ] && o="$(printf '%s' "$o" | jq --arg g "$(b64 $OLD)" --arg t "$(b64 token)" '._credentials={github:{type:$t,token:$g,note:$t}}')"
        { echo "sops: stub"; printf '%s' "$o"; } > "$dir/pvt/Linux-Containers/$h/src/secrets.yaml"
    done
    out="$(env -i PATH="$T/stub:$PATH" HOME="$T/home-$c" CIPHER=Y2lwaGVy SOPS_AGE_KEY=age-secret-stub VAULT_WRITE_DEPLOY_KEY=wk VAULT_DEPLOY_KEY=rk \
        DRY_RUN=false HOLDERS="$holders" GITHUB_WORKSPACE="$dir/ws" STUB_PLAIN="$NEW" STUB_GIT_LOG="$dir/git.log" STUB_VAULT_FIXTURE="$dir/pvt" \
        "$@" bash -c "$EDIT" 2>&1)"; rc=$?
}
vis() { printf '%s\n' "$out" | grep -v '^::add-mask::'; }
art() { echo "$dir/ws/vault-out/Linux-Containers/$1/src/secrets.yaml"; }
doc() { tail -n +2 "$1"; }

echo "── A: write key: pushed, verified, nothing leaked"
run A
ck "A exit 0" "$rc" "0"
ck "A one push to main" "$(grep -c '^push -q origin HEAD:main' "$dir/git.log")" "1"
ck "A one commit" "$(grep -c '^commit ' "$dir/git.log")" "1"
ck "A all holders verified" "$(vis | grep -c ': GH_FLEET_TOKEN set, GH_TOKEN deleted, verified')" "$nh"
ck "A no token and no age key in visible output" "$(vis | grep -c "$NEW\|$OLD\|age-secret-stub")" "0"
ck "A only the holder files are staged" "$(grep '^add ' "$dir/git.log" | grep -o 'secrets.yaml' | wc -l | tr -d ' ')" "$nh"

echo "── B: read key only: no push, ciphertext handed back, content right"
run B VAULT_WRITE_DEPLOY_KEY=
ck "B exit 0" "$rc" "0"
ck "B no push" "$(grep -c '^push' "$dir/git.log")" "0"
allf=1; for h in $holders; do [ -f "$(art $h)" ] || allf=0; done
ck "B every holder file handed back" "$allf" "1"
good=0; for h in $holders; do
    f="$(art $h)"; [ -f "$f" ] || continue
    [ "$(doc "$f" | jq -r .GH_FLEET_TOKEN | sed 's/^enc://' | base64 -d)" = "$NEW" ] \
      && [ "$(doc "$f" | jq 'has("GH_TOKEN")')" = false ] \
      && [ "$(doc "$f" | jq -r .OPENAI_API_KEY | sed 's/^enc://' | base64 -d)" = "other-$h" ] \
      && [ "$(doc "$f" | jq -r ._credentials.github.token | sed 's/^enc://' | base64 -d)" = "$NEW" ] \
      && ! grep -qF "$(printf '%s' "$OLD" | base64 -w0)" "$f" && ! grep -qF "$NEW" "$f" && good=$((good+1))
done
ck "B per file: new token set, GH_TOKEN gone, other secret untouched, _credentials.github.token replaced, old token nowhere, no plaintext" "$good" "$nh"

echo "── C: dry run"
run C DRY_RUN=true
ck "C exit 0, verified, nothing committed or handed back" "$rc$(grep -c '^commit\|^push' "$dir/git.log")$([ -e "$dir/ws/vault-out" ] && echo art)" "00"

echo "── D: a holder without a _credentials.github record still works"
run D NOCRED=1
ck "D exit 0" "$rc" "0"

echo "── E: refusals"
run E1 HOLDERS="$holders user-ai_not-a-holder"
ck "E1 a holder file missing in the vault stops the run before any commit" "$rc$(grep -c '^commit' "$dir/git.log")" "10"
run E2 STUB_PLAIN=ghp_classicclassicclassic
ck "E2 a classic ghp_ value is refused" "$(( rc != 0 ))$(vis | grep -c 'not a fine-grained token')$(grep -c '^commit' "$dir/git.log")" "110"
run E3 STUB_AGE_FAIL=1
ck "E3 a cipher that does not decrypt stops the run" "$(( rc != 0 ))$(grep -c '^commit' "$dir/git.log")" "10"
run E4 SOPS_AGE_KEY=
ck "E4 no SOPS_AGE_KEY stops the run" "$(( rc != 0 ))" "1"
run E5 STUB_PLAIN=
ck "E5 an empty plaintext stops the run" "$(( rc != 0 ))$(grep -c '^commit' "$dir/git.log")" "10"

run E6 STUB_SOPS_CORRUPT=1
ck "E6 a value that does not round-trip stops the run before any commit" "$(( rc != 0 ))$(vis | grep -c 'did not round-trip')$(grep -c '^commit' "$dir/git.log")" "110"
run E7 STUB_SOPS_PLAIN=1
ck "E7 a plaintext token in the file stops the run before any commit" "$(( rc != 0 ))$(vis | grep -c 'plaintext token in the file')$(grep -c '^commit' "$dir/git.log")" "110"

echo "── F: static"
ck "F1 token masked right after decrypt" "$(printf '%s\n' "$EDIT" | grep -c 'echo "::add-mask::\$GH_FLEET_TOKEN"')" "1"
ck "F2 only artifact: vault-out, 1 day" "$(grep -c 'upload-artifact' "$WF")$(grep -c 'name: vault-out' "$WF")$(grep -c 'retention-days: 1' "$WF")" "111"
ck "F3 the workflow token is read-only" "$(grep -A1 '^permissions:' "$WF" | grep -c 'contents: read')" "1"
ck "F4 no token on any argv: sops/age are fed through env and pipes" "$(printf '%s\n' "$EDIT" | grep -E '^[^#]*(sops|age) ' | grep -c '\$GH_FLEET_TOKEN"* *\(;\|$\)' )" "0"

echo "── fleet-token-apply: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
