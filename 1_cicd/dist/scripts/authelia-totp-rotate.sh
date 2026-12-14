#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/ops/authelia-totp-rotate.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# ── Authelia TOTP seed rotation, phone first (#1884) ──
#
# The owner must never be locked out, so the new seed goes to the phone BEFORE Authelia uses it:
#
# PHASE=mint     CI generates a new seed (160 random bits, base32), seals it with sops to the fleet age
#                recipient as the vault file Identity/authelia-totp/next.sops.yaml (key
#                AUTHELIA_USER_ME_TOTP_SECRET_NEXT plus a _credentials.authelia_totp_next record with the
#                otpauth URI the authenticator app enrols from; the phone reads it from the sealed bundle).
#                Nothing live changes. Refuses to replace an existing NEXT seed unless FORCE=true.
# PHASE=promote  only with REENROLLED=yes (the re-enrolment flag: the owner enrolled NEXT on the phone):
#                calm gate on gcp-proxy, then the NEXT seed becomes AUTHELIA_USER_ME_TOTP_SECRET in
#                Linux-Containers/infra-sec_authelia/src/secrets.yaml (every other key kept), published.
# PHASE=gate / dispatch / probe (the workflow's ship = these three jobs; gate and dispatch need REENROLLED=yes):
#                calm gate, Ship infra-sec_authelia to gcp-proxy (auth-plane named dispatch, waited for without
#                holding the WireGuard runner key), then a 2-minute probe (auth health 200 and a gated route answering 302, every
#                10 s) and the log check (no otpauth line in the new container's log; the old container and
#                its log are gone with the recreate).
#
# The seed is never printed: masked, kept in a 0700 tmpfs dir, shredded at the end.
set -euo pipefail
PHASE="${PHASE:?PHASE=mint|promote|gate|dispatch|probe}"
SSH_OPTS="${SSH_OPTS:--o BatchMode=yes -o ConnectTimeout=20}"
USER_ID="me@diegonmarcos.com"; ISSUER="diegonmarcos.com"
NEXT_REL="Identity/authelia-totp/next.sops.yaml"
LIVE_REL="Linux-Containers/infra-sec_authelia/src/secrets.yaml"

W="$(mktemp -d -p /dev/shm)"; chmod 700 "$W"
trap 'find "$W" -type f -exec shred -u {} + 2>/dev/null || true; rm -rf "$W" ~/.ssh/id_vault || true' EXIT
umask 077

need_flag() {
  [ "${REENROLLED:-}" = "yes" ] || { echo "::error::re-enrolment flag not set: enrol the NEXT seed on the phone first, then dispatch with reenrolled=yes"; exit 1; }
}

calm_gate() {  # load1 < 3, MemAvailable > 200 MB, caddy + authelia healthy, auth health 200
  # shellcheck disable=SC2086
  local out; out="$(ssh $SSH_OPTS gcp-proxy 'read l1 _ < /proc/loadavg; m=$(awk "/MemAvailable/{print int(\$2/1024)}" /proc/meminfo);
    c=$(docker inspect -f "{{.State.Health.Status}}" caddy 2>/dev/null); a=$(docker inspect -f "{{.State.Health.Status}}" authelia 2>/dev/null);
    h=$(curl -s -o /dev/null -w "%{http_code}" -m 8 http://10.0.0.1:9091/api/health); echo "$l1 $m $c $a $h"')"
  read -r L1 MEM CADDY AUTH HEALTH <<< "$out"
  echo "calm gate: load1=$L1 MemAvailable=${MEM}MB caddy=$CADDY authelia=$AUTH auth-health=$HEALTH"
  awk -v l="$L1" 'BEGIN{exit !(l < 3)}' && [ "${MEM:-0}" -gt 200 ] && [ "$CADDY" = healthy ] && [ "$AUTH" = healthy ] && [ "$HEALTH" = 200 ] \
    || { echo "::error::calm gate closed; nothing changed"; exit 1; }
}

vault_clone() {
  VKEY="${VAULT_WRITE_DEPLOY_KEY:-$VAULT_DEPLOY_KEY}"
  [ -n "$VKEY" ] || { echo "::error::no vault deploy key"; exit 1; }
  mkdir -p ~/.ssh && chmod 700 ~/.ssh
  printf '%s\n' "$VKEY" > ~/.ssh/id_vault; chmod 600 ~/.ssh/id_vault
  ssh-keyscan github.com >> ~/.ssh/known_hosts 2>/dev/null
  export GIT_SSH_COMMAND="ssh -i $HOME/.ssh/id_vault -o IdentitiesOnly=yes"
  git clone -q --depth 1 git@github.com:diegonmarcos/cloud-me-pvt-vault.git "$W/pvt"
}

publish() {  # $1 = commit message, $2.. = paths
  local msg="$1"; shift
  bash 1_cicd/src/scripts/vault-publish-encrypted.sh "$W/pvt" "$msg" "$@"
  if [ -n "${VAULT_WRITE_DEPLOY_KEY:-}" ]; then echo "pushed=true" >> "${GITHUB_OUTPUT:-/dev/null}"; else echo "pushed=false" >> "${GITHUB_OUTPUT:-/dev/null}"; fi
}

RECIP="$(grep -m1 -oE 'age1[a-z0-9]+' 2_sops/sops.yaml 2>/dev/null || true)"
case "$PHASE" in mint|promote) [ -n "$RECIP" ] || { echo "::error::no age recipient in 2_sops/sops.yaml"; exit 1; } ;; esac

case "$PHASE" in
mint)
  vault_clone
  if [ -f "$W/pvt/$NEXT_REL" ] && [ "${FORCE:-false}" != true ]; then
    echo "::error::a NEXT seed already exists ($NEXT_REL); it may already be on the phone. Pass force=true only to replace it."; exit 1
  fi
  SEED="$(python3 -I -c 'import base64,secrets;print(base64.b32encode(secrets.token_bytes(20)).decode().rstrip("="))')"
  echo "::add-mask::$SEED"
  [ "${#SEED}" -eq 32 ] || { echo "::error::seed generation failed"; exit 1; }
  URI="otpauth://totp/${ISSUER}:${USER_ID/@/%40}?secret=${SEED}&issuer=${ISSUER}&algorithm=SHA1&digits=6&period=30"
  echo "::add-mask::$URI"
  printf 'AUTHELIA_USER_ME_TOTP_SECRET_NEXT: %s\n_credentials:\n  authelia_totp_next:\n    type: totp\n    secret: %s\n    uri: "%s"\n    note: "#1884 NEXT Authelia TOTP seed for %s, minted by authelia-totp-rotate run %s on %s; NOT live. Enrol it in the authenticator app, then dispatch phase=promote and phase=ship with reenrolled=yes."\n' \
    "$SEED" "$SEED" "$URI" "$USER_ID" "${GITHUB_RUN_ID:-local}" "$(date -u +%Y-%m-%d)" > "$W/next.yaml"
  mkdir -p "$W/pvt/$(dirname "$NEXT_REL")"
  (cd "$W" && sops --encrypt --age "$RECIP" --input-type yaml --output-type yaml "$W/next.yaml" > "$W/pvt/$NEXT_REL")
  grep -q '^sops:' "$W/pvt/$NEXT_REL" && ! grep -qF "$SEED" "$W/pvt/$NEXT_REL" || { echo "::error::sealing failed"; exit 1; }
  publish "authelia TOTP: NEXT seed minted and sealed, not live (#1884, authelia-totp-rotate run ${GITHUB_RUN_ID:-local})" "$NEXT_REL"
  echo "NEXT seed sealed at $NEXT_REL. Live Authelia is unchanged."
  ;;
promote)
  need_flag; calm_gate
  [ -n "${SOPS_AGE_KEY:-}" ] || { echo "::error::SOPS_AGE_KEY is not available"; exit 1; }
  vault_clone
  [ -f "$W/pvt/$NEXT_REL" ] || { echo "::error::no NEXT seed; run phase=mint first"; exit 1; }
  (cd "$W" && sops -d --input-type yaml --output-type json "$W/pvt/$NEXT_REL" > "$W/next.json")
  (cd "$W" && sops -d --input-type yaml --output-type json "$W/pvt/$LIVE_REL" > "$W/live.json")
  python3 -I - "$W/next.json" "$W/live.json" "$W/new.json" <<'PY'
import json, sys
nxt, live = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))
seed = nxt["AUTHELIA_USER_ME_TOTP_SECRET_NEXT"]
print("::add-mask::" + seed, flush=True)
before = set(live)
live["AUTHELIA_USER_ME_TOTP_SECRET"] = seed
cred = live.setdefault("_credentials", {}).setdefault("user_me_totp", {})
for k in ("secret", "totp_secret", "value", "token"):
    if k in cred: cred[k] = seed
if "uri" in cred: cred["uri"] = nxt["_credentials"]["authelia_totp_next"]["uri"]
cred["note"] = "Authelia TOTP seed for me@diegonmarcos.com, rotated by #1884 (enrolled on the phone first)"
assert set(live) >= before, "a key was lost"
json.dump(live, open(sys.argv[3], "w"))
PY
  (cd "$W" && sops --encrypt --age "$RECIP" --input-type json --output-type yaml "$W/new.json" > "$W/pvt/$LIVE_REL")
  grep -q '^sops:' "$W/pvt/$LIVE_REL" || { echo "::error::sealing failed"; exit 1; }
  publish "authelia TOTP: the enrolled NEXT seed becomes AUTHELIA_USER_ME_TOTP_SECRET (#1884, run ${GITHUB_RUN_ID:-local})" "$LIVE_REL"
  ;;
gate)
  need_flag; calm_gate
  ;;
dispatch)
  need_flag
  : "${GH_TOKEN:?GH_TOKEN}"; : "${REPO:?REPO}"
  since="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  gh api -X POST "repos/$REPO/actions/workflows/ship.yml/dispatches" -f ref=main -f "inputs[services]=infra-sec_authelia" -f "inputs[vm]=gcp-proxy"
  id=""; for _ in $(seq 1 30); do sleep 10
    id="$(gh api "repos/$REPO/actions/workflows/ship.yml/runs?event=workflow_dispatch&created=>=$since&per_page=5" --jq '.workflow_runs | sort_by(.created_at) | .[0].id // empty')"
    [ -n "$id" ] && break; done
  [ -n "$id" ] || { echo "::error::Ship run not found"; exit 1; }
  echo "Ship run $id"
  while :; do c="$(gh api "repos/$REPO/actions/runs/$id" --jq '.status + " " + (.conclusion // "")')"; case "$c" in completed*) break ;; esac; sleep 30; done
  echo "Ship $id: $c"; [ "$c" = "completed success" ] || { echo "::error::Ship $id did not succeed"; exit 1; }
  ;;
probe)
  bad=0
  for i in $(seq 1 12); do
    # shellcheck disable=SC2086
    r="$(ssh $SSH_OPTS gcp-proxy 'h=$(curl -s -o /dev/null -w "%{http_code}" -m 8 http://10.0.0.1:9091/api/health); g=$(curl -s -o /dev/null -w "%{http_code}" -m 8 --resolve c3-pvt.diegonmarcos.com:443:10.0.0.1 https://c3-pvt.diegonmarcos.com/cloud-infra-mcp/mcp); echo "$h $g"')"
    echo "probe $i/12: auth-health/gated-route = $r"; case "$r" in "200 302"|"200 401") ;; *) bad=$((bad+1)) ;; esac
    sleep 10
  done
  # shellcheck disable=SC2086
  n="$(ssh $SSH_OPTS gcp-proxy 'docker logs authelia 2>&1 | grep -c otpauth || true')"
  echo "otpauth lines in the authelia log: $n"
  [ "$bad" -eq 0 ] && [ "$n" = 0 ] || { echo "::error::2-minute probe failed ($bad bad samples) or the seed reached the log ($n)"; exit 1; }
  ;;
*) echo "::error::PHASE must be mint, promote, gate, dispatch or probe"; exit 2 ;;
esac
