#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_agent_credential_scope.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #439: tests 9_others/src/agent-credential-audit.sh and the data in
# 9_others/agent-credential-policy.json.
#
# Runs the REAL audit script. GitHub is replaced by a stub curl that returns a
# stored response header, and gh by a stub that returns a stored token. So the
# checks work offline and give the same result on every machine. Expected values
# are computed from the policy file, never typed in here:
#   excess = measured scopes minus allowed_classic_scopes
#
# The tester also compares the policy's holder list with the containers whose
# sops files really declare the token, so a new container cannot get the agent
# credential without anyone noticing.
set -u

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TOOL="$ROOT/9_others/src/agent-credential-audit.sh"
POLICY="$ROOT/9_others/agent-credential-policy.json"
for f in "$TOOL" "$POLICY"; do [ -f "$f" ] || { echo "::error::missing $f"; exit 1; }; done
command -v jq >/dev/null || { echo "::error::jq is required"; exit 1; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT INT TERM
pass=0; fail=0
ck() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "  ok   $1"; \
       else fail=$((fail+1)); echo "  FAIL $1 (want '$3', got '$2')"; fi; }

# ── stubs ─────────────────────────────────────────────────────────────────────
mkdir -p "$T/bin" "$T/home"
cat > "$T/bin/curl" <<'EOF'
#!/usr/bin/env bash
printf 'called\n' >> "$STUB_CALLS"
for a in "$@"; do case "$a" in @*) cp "${a#@}" "$STUB_SEEN_HEADER";; esac; done
printf 'HTTP/2 %s\r\n' "${STUB_CODE:-200}"
# Case I: a token containing OVER gets STUB_OVER_SCOPES, so one holder can be
# over-scoped while the others are not.
for a in "$@"; do case "$a" in @*) grep -q OVER "${a#@}" && [ -n "${STUB_OVER_SCOPES:-}" ] && STUB_SCOPES="$STUB_OVER_SCOPES";; esac; done
[ -n "${STUB_SCOPES+x}" ] && printf 'x-oauth-scopes: %s\r\n' "$STUB_SCOPES"
[ -n "${STUB_EXPIRY:-}" ] && printf 'github-authentication-token-expiration: %s\r\n' "$STUB_EXPIRY"
printf 'content-type: application/json\r\n\r\n'
EOF
cat > "$T/bin/gh" <<'EOF'
#!/usr/bin/env bash
[ "$1 $2" = "auth token" ] && [ -n "${STUB_GH_TOKEN:-}" ] && { printf '%s\n' "$STUB_GH_TOKEN"; exit 0; }
exit 1
EOF
# sops -d --extract '["VAR"]' FILE -> contents of FILE.tok.VAR; no such file = that key is absent, decrypt fails.
cat > "$T/bin/sops" <<'EOF'
#!/usr/bin/env bash
f="${@: -1}"; k=""
while [ $# -gt 1 ]; do [ "$1" = "--extract" ] && k="$(printf '%s' "$2" | sed 's/^\["//; s/"\]$//')"; shift; done
[ -f "$f.tok.$k" ] && { cat "$f.tok.$k"; exit 0; }; exit 1
EOF
chmod +x "$T/bin/curl" "$T/bin/gh" "$T/bin/sops"

var="$(jq -r .env_var "$POLICY")"
FAKE="fake-token-for-test-439"
measured="$(jq -r '.measured_2026_09_24.x_oauth_scopes | join(", ")' "$POLICY")"
want_excess="$(jq -r '(.measured_2026_09_24.x_oauth_scopes - .allowed_classic_scopes) | sort | join(" ")' "$POLICY")"
allowed="$(jq -r '.allowed_classic_scopes | join(", ")' "$POLICY")"

# run <case> [VAR=val ...]: runs the audit with a clean env and the stubs first
# on PATH. Sets $out and $rc.
run() {
    local c="$1"; shift
    : > "$T/calls.$c"
    out="$(env -i PATH="$T/bin:$PATH" HOME="$T/home" AGENT_GIT_TREE="$T/tree" \
        STUB_CALLS="$T/calls.$c" STUB_SEEN_HEADER="$T/hdr.$c" "$@" bash "$TOOL" 2>&1)"; rc=$?
}
calls() { wc -l < "$T/calls.$1" | tr -d ' '; }

echo "── A: the token measured 2026-09-24 is reported over-scoped"
run A "$var=$FAKE" STUB_SCOPES="$measured"
ck "A exit 1" "$rc" "1"
ck "A excess == measured - allowed (from policy)" \
   "$(printf '%s\n' "$out" | sed -n 's/^  excess: //p' | sort | paste -sd' ' -)" "$want_excess"
ck "A delete_repo is in the computed excess (policy not emptied)" \
   "$(printf '%s\n' $want_excess | grep -cx delete_repo)" "1"
ck "A token sent in a header file, never on argv" "$(grep -c "$FAKE" "$T/hdr.A")" "1"
ck "A token never printed" "$(printf '%s' "$out" | grep -c "$FAKE")" "0"

echo "── B: classic token holding exactly the allowed scopes passes"
run B "$var=$FAKE" STUB_SCOPES="$allowed"
ck "B exit 0" "$rc" "0"

echo "── C: fine-grained token (no x-oauth-scopes header) passes, labelled"
run C "$var=fake-fine-grained-439"
ck "C exit 0" "$rc" "0"
ck "C says fine-grained" "$(printf '%s' "$out" | grep -c '^fine-grained token')" "1"

echo "── D: no credential anywhere -> exit 2 before any network call"
run D
ck "D exit 2" "$rc" "2"
ck "D curl never called" "$(calls D)" "0"

echo "── E: env var empty but gh holds a token (hermes shape) -> still audited"
run E STUB_GH_TOKEN="$FAKE" STUB_SCOPES="$measured"
ck "E exit 1 (audited the gh token)" "$rc" "1"
ck "E source reported as gh" "$(printf '%s' "$out" | grep -c '^credential source: gh auth token')" "1"

echo "── F: GitHub rejects the token -> exit 2, never a pass"
run F "$var=$FAKE" STUB_CODE=401
ck "F exit 2" "$rc" "2"

echo "── G: a repo-local store helper and a plaintext copy are both reported"
mkdir -p "$T/tree/r"; git init -q "$T/tree/r"; git -C "$T/tree/r" config credential.helper store
printf 'https://x-access-token:%s@github.com\n' "$FAKE" > "$T/home/.git-credentials"
run G "$var=$FAKE" STUB_SCOPES="$allowed"
ck "G store helper reported" "$(printf '%s' "$out" | grep -c 'credential.helper=store.*/tree/r$')" "1"
ck "G plaintext copy reported" "$(printf '%s' "$out" | grep -c 'plaintext copy on disk: .*/.git-credentials$')" "1"
rm -rf "$T/tree" "$T/home/.git-credentials"

echo "── H: policy.holders == containers whose sops secrets declare the token"
C=""
for _try in "$ROOT/a_solutions" "$ROOT/../cloud-u-containers"; do
    [ -d "$_try/$(jq -r ".holders[0]" "$POLICY")" ] && { C="$_try"; break; }
done
if [ -z "$C" ]; then
    fail=$((fail+1)); echo "  FAIL H cloud-u-containers checkout not found (a_solutions or ../cloud-u-containers)"
else
    fv="$(jq -r '.fine_grained_env_var' "$POLICY")"
    # #2170: a holder declares the classic key now and the fine-grained key after the cut-over.
    actual="$(grep -lE "^($var|$fv):" "$C"/*/src/secrets.yaml 2>/dev/null | sed "s|^$C/||; s|/src/secrets.yaml$||" | sort | paste -sd' ' -)"
    ck "H holders match sops" "$actual" "$(jq -r '.holders | sort | join(" ")' "$POLICY")"
    src="$(jq -r .repository_access.source "$POLICY")"
    n="$(jq -r "$(jq -r .repository_access.jq "$POLICY") | length" "$C/${src#cloud-u-containers/}" 2>/dev/null)"
    ck "H repository_access resolves to >=1 repo from runtime.repos" "$([ "${n:-0}" -ge 1 ] && echo yes)" "yes"
fi

echo "── I: the guard probes the token each holder DECLARES in sops (#359)"
GUARD="$ROOT/9_others/src/agent-credential-declared-guard.sh"
holders="$(jq -r '.holders[]' "$POLICY")"
nh="$(printf '%s\n' $holders | grep -c .)"
first="$(printf '%s\n' $holders | head -1)"
# The scope the brief names, taken from the measured token, never typed as data.
enterprise="$(jq -r '(.measured_2026_09_24.x_oauth_scopes - .allowed_classic_scopes)[] | select(. == "admin:enterprise")' "$POLICY")"
ck "I admin:enterprise is measured AND outside allowed_classic_scopes" "$enterprise" "admin:enterprise"
fvar="$(jq -r .fine_grained_env_var "$POLICY")"
mkc() { # mkc <holder> <token|-> [key]: fake container sops file (+ decryptable value under key, default env_var)
    local k="${3:-$var}"
    mkdir -p "$T/c/$1/src"; printf '%s: ENC[AES256_GCM,data:x,type:str]\n' "$k" > "$T/c/$1/src/secrets.yaml"
    rm -f "$T/c/$1/src/secrets.yaml.tok."*; [ "$2" = "-" ] || printf '%s' "$2" > "$T/c/$1/src/secrets.yaml.tok.$k"; }
rung() { local c="$1"; shift; : > "$T/calls.$c"
    out="$(env -i PATH="$T/bin:$PATH" STUB_CALLS="$T/calls.$c" STUB_SEEN_HEADER="$T/hdr.$c" \
        AGENT_CONTAINERS_ROOT="$T/c" "$@" bash "$GUARD" 2>&1)"; rc=$?; }

for h in $holders; do mkc "$h" "fake-ok-$h-359"; done
rung I1 STUB_SCOPES="$allowed"
ck "I1 every holder within policy -> exit 0" "$rc" "0"
ck "I1 every holder was probed (from policy.holders)" "$(calls I1)" "$nh"

mkc "$first" "fake-OVER-$first-359"
rung I2 STUB_SCOPES="$allowed" STUB_OVER_SCOPES="$allowed, $enterprise"
ck "I2 one holder declares admin:enterprise -> exit 1" "$rc" "1"
ck "I2 the error names that holder" "$(printf '%s' "$out" | grep -c "::error::$first declares an over-scoped")" "1"
ck "I2 only that holder is flagged" "$(printf '%s' "$out" | grep -c 'declares an over-scoped')" "1"
ck "I2 admin:enterprise is listed as excess" "$(printf '%s\n' "$out" | grep -cx "  excess: $enterprise")" "1"
ck "I2 no token printed" "$(printf '%s' "$out" | grep -c 'fake-\(ok\|OVER\)-')" "0"

mkc "$first" "-"
rung I3 STUB_SCOPES="$allowed"
ck "I3 a holder whose sops value cannot be decrypted -> exit 1, never a pass" "$rc" "1"
ck "I3 it says so" "$(printf '%s' "$out" | grep -c "::error::$first: could not decrypt")" "1"

echo "── J: the vault is excluded from the agent token (#2170)"
excl="$(jq -r '.repository_access.excluded_repos[]' "$POLICY")"
ck "J1 the policy excludes the vault repo" "$(printf '%s\n' $excl | grep -cx 'cloud-me-pvt-vault')" "1"
ck "J2 the repo list is never empty (not vacuous)" "$([ -n "$C" ] && [ "${n:-0}" -ge 1 ] && echo yes)" "yes"
if [ -n "$C" ]; then
    rl="$(jq -r "$(jq -r .repository_access.jq "$POLICY") | .[]" "$C/${src#cloud-u-containers/}")"
    rd="$(jq -r '.runtime.repos[] | .dir // empty' "$C/${src#cloud-u-containers/}")"
    leak=0; for e in $excl; do printf '%s\n' $rl $rd | grep -qE "^($e|cloud-vault)$" && leak=$((leak+1)); done
    ck "J3 no excluded repo (nor its checkout dir cloud-vault) is in runtime.repos" "$leak" "0"
    ck "J4 plus_repos holds no excluded repo" "$(jq -r '.repository_access.plus_repos[]' "$POLICY" | grep -cE "/(cloud-me-pvt-vault|cloud-vault)$")" "0"
fi

echo "── K: the declared key is the fine-grained one when present (#2170)"
h1="$first"
mkc "$h1" "fake-classic-$h1-359" "$var"; mkc "$h1" "fake-fleet-$h1-359" "$fvar" 2>/dev/null
# mkc clears earlier .tok.* files, so rebuild both keys for the holder explicitly
printf '%s' "fake-classic-OVER-$h1-359" > "$T/c/$h1/src/secrets.yaml.tok.$var"
printf '%s' "fake-fleet-$h1-359" > "$T/c/$h1/src/secrets.yaml.tok.$fvar"
for h in $holders; do [ "$h" = "$h1" ] || mkc "$h" "fake-ok-$h-359"; done
rung K1 STUB_SCOPES="$allowed" STUB_OVER_SCOPES="$allowed, $enterprise"
ck "K1 both keys present: the fleet key is probed, not the over-scoped classic one -> exit 0" "$rc" "0"
ck "K1 it says which key it used" "$(printf '%s' "$out" | grep -c "^declared key: $fvar")" "1"
rm -f "$T/c/$h1/src/secrets.yaml.tok.$var"
rung K2 STUB_SCOPES="$allowed"
ck "K2 only the fleet key left (GH_TOKEN deleted, post cut-over) -> exit 0" "$rc" "0"
rm -f "$T/c/$h1/src/secrets.yaml.tok.$fvar"; printf '%s' "fake-classic-OVER-$h1-359" > "$T/c/$h1/src/secrets.yaml.tok.$var"
rung K3 STUB_SCOPES="$allowed" STUB_OVER_SCOPES="$allowed, $enterprise"
ck "K3 only the classic key (before cut-over) is still probed and flagged -> exit 1" "$rc" "1"

echo "── L: expiry alert 14 days ahead (#2170)"
warn="$(jq -r .expiry_warn_days "$POLICY")"
ck "L0 the window is 14 days, from the policy" "$warn" "14"
NOW=1800000000
ex() { date -u -d "@$(( NOW + $1 * 86400 + ${2:-0} ))" '+%Y-%m-%d %H:%M:%S UTC'; }
run L1 "$fvar=fake-fleet-439" AGENT_CREDENTIAL_NOW=$NOW STUB_EXPIRY="$(ex $((warn + 2)))"
ck "L1 fine-grained, expires in warn+2 days -> exit 0" "$rc" "0"
ck "L1 days left printed" "$(printf '%s' "$out" | grep -c '^token expiry: .*days left')" "1"
run L2 "$fvar=fake-fleet-439" AGENT_CREDENTIAL_NOW=$NOW STUB_EXPIRY="$(ex $((warn - 1)))"
ck "L2 expires in warn-1 days -> exit 3" "$rc" "3"
ck "L2 alert says EXPIRES" "$(printf '%s' "$out" | grep -c '::error::TOKEN EXPIRES in')" "1"
run L3 "$fvar=fake-fleet-439" AGENT_CREDENTIAL_NOW=$NOW STUB_EXPIRY="$(ex 0 -3600)"
ck "L3 expired an hour ago -> exit 3" "$rc" "3"
ck "L3 alert says EXPIRED" "$(printf '%s' "$out" | grep -c '::error::TOKEN EXPIRED')" "1"
run L4 "$fvar=fake-fleet-439" AGENT_CREDENTIAL_NOW=$NOW STUB_EXPIRY="not a date"
ck "L4 unreadable expiry is never a pass -> exit 3" "$rc" "3"
run L5 "$var=$FAKE" STUB_SCOPES="$allowed" AGENT_CREDENTIAL_NOW=$NOW STUB_EXPIRY="$(ex 1)"
ck "L5 classic within policy but expiring -> exit 3" "$rc" "3"
run L6 "$var=$FAKE" STUB_SCOPES="$measured" AGENT_CREDENTIAL_NOW=$NOW STUB_EXPIRY="$(ex 1)"
ck "L6 over-scoped AND expiring -> exit 1 (scope wins)" "$rc" "1"
run L7 "$fvar=fake-fleet-439" AGENT_CREDENTIAL_NOW=$NOW
ck "L7 no expiry header -> exit 0, says so" "$rc$(printf '%s' "$out" | grep -c 'no github-authentication-token-expiration header')" "01"
ck "L8 the token is never printed" "$(printf '%s' "$out" | grep -c 'fake-fleet-439')" "0"
mkc "$h1" "fake-fleet-$h1" "$fvar"
for h in $holders; do mkc "$h" "fake-ok-$h-359" "$fvar"; done
rung L9 STUB_SCOPES="$allowed" AGENT_CREDENTIAL_NOW=$NOW STUB_EXPIRY="$(ex 3)"
ck "L9 the guard goes red for an expiring holder token -> exit 1" "$rc" "1"
ck "L9 the error says expiring, not over-scoped" "$(printf '%s' "$out" | grep -c 'expired or expires within expiry_warn_days')" "$nh"

echo "── agent-credential-scope: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
