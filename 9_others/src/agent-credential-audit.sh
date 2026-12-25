#!/usr/bin/env bash
# #439: check the GitHub credential an agent holds against
# 9_others/agent-credential-policy.json. It never prints the token.
#
# Exit 0  GitHub accepts the token and it is not expiring. Scopes are NOT checked (#2302).
# Exit 2  no token was found, or GitHub did not accept it (so nothing was checked)
# Exit 3  (#2170) the token expires in policy.expiry_warn_days (default 14)
#         or fewer days, has expired, or its expiry header could not be read. Read from the
#         github-authentication-token-expiration response header; only the date and the days
#         left are printed.
#
# Looks in both places an agent can get a token: $GH_TOKEN and `gh auth token`.
# In hermes tool shells GH_TOKEN is stripped but gh still has the token on
# disk, so checking only the env var would wrongly report "no token".
set -u

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
POLICY="${AGENT_CREDENTIAL_POLICY:-$ROOT/9_others/agent-credential-policy.json}"
API="${GITHUB_API_URL:-https://api.github.com}"
[ -f "$POLICY" ] || { echo "::error::policy not found at $POLICY"; exit 2; }
command -v jq >/dev/null || { echo "::error::jq is required"; exit 2; }

var="$(jq -r '.env_var' "$POLICY")"
fvar="$(jq -r '.fine_grained_env_var // empty' "$POLICY")"
tok=""; src=""
[ -n "$fvar" ] && [ -n "${!fvar:-}" ] && { tok="${!fvar}"; src="\$$fvar"; }
[ -n "$tok" ] || { tok="${!var:-}"; src="\$$var"; }
if [ -z "$tok" ] && command -v gh >/dev/null; then
    tok="$(env -u "$var" gh auth token 2>/dev/null || true)"; src="gh auth token"
fi
[ -n "$tok" ] || { echo "NO CREDENTIAL: \$$var is empty and gh has no token"; exit 2; }
echo "credential source: $src"

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
# The header goes in a file so the token never shows up in argv (ps).
printf 'Authorization: Bearer %s\n' "$tok" > "$T/h"
curl -sS -D - -o /dev/null -H @"$T/h" "$API/user" > "$T/resp" 2>/dev/null
code="$(tr -d '\r' < "$T/resp" | awk 'NR==1{print $2}')"
[ "$code" = "200" ] || { echo "GitHub rejected the credential (HTTP ${code:-none}); scopes not checked"; exit 2; }

# #2170: expiry. GitHub sends github-authentication-token-expiration ("2027-01-01 10:00:00 UTC")
# for a token that has one. AGENT_CREDENTIAL_NOW (epoch seconds) is for the tests.
expiry_rc=0
warn_days="$(jq -r '.expiry_warn_days // 14' "$POLICY")"
exp="$(tr -d '\r' < "$T/resp" | sed -n 's/^[Gg]ithub-[Aa]uthentication-[Tt]oken-[Ee]xpiration: *//p' | head -1)"
if [ -n "$exp" ]; then
    exp_ts="$(date -u -d "$exp" +%s 2>/dev/null || true)"
    now_ts="${AGENT_CREDENTIAL_NOW:-$(date -u +%s)}"
    if [ -z "$exp_ts" ]; then
        echo "::error::token expiry header could not be read ('$exp'); expiry not checked"; expiry_rc=3
    else
        left=$(( (exp_ts - now_ts) / 86400 ))
        if [ "$exp_ts" -le "$now_ts" ]; then
            echo "::error::TOKEN EXPIRED on $exp"; expiry_rc=3
        elif [ "$left" -le "$warn_days" ]; then
            echo "::error::TOKEN EXPIRES in $left day(s) ($exp), inside the $warn_days-day alert window: renew it"; expiry_rc=3
        else
            echo "token expiry: $exp ($left days left, alert at $warn_days)"
        fi
    fi
else
    echo "token expiry: no github-authentication-token-expiration header (no expiry set)"
fi

# Reported but not counted as failure: plaintext copies on disk. These widen
# who can read the token, but they do not add scopes.
for f in "$HOME/.git-credentials" "$HOME/.config/gh/hosts.yml"; do
    [ -f "$f" ] && grep -qF -- "$tok" "$f" 2>/dev/null && echo "plaintext copy on disk: $f"
done
tree="${AGENT_GIT_TREE:-$HOME/git}"
for g in "$tree"/*/.git; do
    [ -d "$g" ] || continue
    git --git-dir="$g" config --local --get-all credential.helper 2>/dev/null | grep -qx store \
        && echo "repo-local credential.helper=store (copies the token into \$HOME): ${g%/.git}"
done

if tr -d '\r' < "$T/resp" | grep -qi '^x-oauth-scopes:'; then
    echo "classic token accepted by GitHub (scopes not checked, #2302)"
else
    echo "fine-grained token accepted by GitHub"
fi
exit "$expiry_rc"
