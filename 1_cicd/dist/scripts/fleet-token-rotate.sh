#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/ops/fleet-token-rotate.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# ── Fleet token rotation through the token engine (#2057, #1885) ──
#
# The router's public-fallback bearer (ROUTER_BEARER of infra-api_cloudy-all-mcp) is a fleet token
# (ft_) of the token engine (infra-sec_cloudy-ai-tokens-api): listed, revocable, bound to the one
# host the router dials on its public fallback, 90-day life. Nobody mints it by hand; this script,
# run by the declared workflow fleet-token-rotate.yml, does:
#
# PHASE=mint    mint a new ft_ token through the engine's admin path (admin_cli.py inside the
#               tokens-api container on oci-apps, over the fleet SSH key), seal it with sops to the
#               fleet age recipient as a fresh Linux-Containers/<svc>/src/secrets.yaml in the vault,
#               publish (push with the write key, else hand back ciphertext for an operator commit).
#               The previous token stays active, so nothing breaks before the Ship.
# PHASE=verify  after the Ship: (1) the value the router container runs with is an ACTIVE engine
#               token of the declared name; (2) that value passes forward_auth on c3-pvt: an MCP
#               initialize on /cloud-infra-mcp/mcp answers 200 (the valid-ft_ proof of #1885);
#               (3) one public route the router dials (its catalog URL for
#               cloudy-apps-communication-mcp) answers 200 with it; (4) control: an unknown ft_ is
#               refused 401; then (5) every other active token of the declared name is revoked.
#
# Token values never reach a log: they are masked, kept in a 0700 tmpfs dir, piped between
# containers on the VM, and the engine's answers carry metadata only.
set -euo pipefail
PHASE="${PHASE:?PHASE=mint|verify}"
TOKEN="${TOKEN:-router-bearer}"
SSH_OPTS="${SSH_OPTS:--o BatchMode=yes -o ConnectTimeout=20}"
ACTOR="fleet-token-rotate/${GITHUB_RUN_ID:-local}"
ENGINE_VM=oci-apps
ENGINE_CT=cloudy-ai-tokens-api

# Declared token catalog: name -> audience, scopes, ttl, service dir, VM, container, env key, check URLs.
case "$TOKEN" in
  router-bearer)
    AUDIENCE="c3-pvt.diegonmarcos.com"; SCOPES="mcp:router"; TTL_DAYS=90
    SVC=infra-api_cloudy-all-mcp; SVC_VM=oci-apps; SVC_CT=cloudy-all-mcp; KEY=ROUTER_BEARER
    FA_URL="https://c3-pvt.diegonmarcos.com/cloud-infra-mcp/mcp"
    ROUTE_URL="https://c3-pvt.diegonmarcos.com/cloudy-apps-communication-mcp/mcp" ;;
  *) echo "::error::unknown token '$TOKEN' (declared: router-bearer)"; exit 2 ;;
esac

W="$(mktemp -d -p /dev/shm)"; chmod 700 "$W"
trap 'find "$W" -type f -exec shred -u {} + 2>/dev/null || true; rm -rf "$W" ~/.ssh/id_vault || true' EXIT
umask 077

engine() {  # admin_cli inside the engine container; stdin passes through
  # shellcheck disable=SC2086
  ssh $SSH_OPTS "$ENGINE_VM" "docker exec -i -u 10001 $ENGINE_CT python3 /app/admin_cli.py $*"
}

case "$PHASE" in
mint)
  RECIP="$(grep -m1 -oE 'age1[a-z0-9]+' 2_sops/sops.yaml)"
  [ -n "$RECIP" ] || { echo "::error::no age recipient in 2_sops/sops.yaml"; exit 1; }
  engine mint --name "$TOKEN" --audience "$AUDIENCE" --scopes "$SCOPES" --ttl-days "$TTL_DAYS" --actor "$ACTOR" < /dev/null > "$W/mint.json"
  VAL="$(python3 -I -c 'import json,sys;print(json.load(open(sys.argv[1]))["value"])' "$W/mint.json")"
  echo "::add-mask::$VAL"
  case "$VAL" in ft_?*) ;; *) echo "::error::engine returned no ft_ value"; exit 1 ;; esac
  read -r TID EXP < <(python3 -I -c 'import json,sys;d=json.load(open(sys.argv[1]));print(d["id"],d["expires_at"])' "$W/mint.json")
  EXP_DATE="$(date -u -d "@$EXP" +%Y-%m-%d)"
  echo "minted $TOKEN: id=$TID audience=$AUDIENCE scopes=$SCOPES expires=$EXP_DATE"

  VKEY="${VAULT_WRITE_DEPLOY_KEY:-$VAULT_DEPLOY_KEY}"
  [ -n "$VKEY" ] || { echo "::error::no vault deploy key"; exit 1; }
  mkdir -p ~/.ssh && chmod 700 ~/.ssh
  printf '%s\n' "$VKEY" > ~/.ssh/id_vault; chmod 600 ~/.ssh/id_vault
  ssh-keyscan github.com >> ~/.ssh/known_hosts 2>/dev/null
  GIT_SSH_COMMAND="ssh -i $HOME/.ssh/id_vault -o IdentitiesOnly=yes" git clone -q --depth 1 git@github.com:diegonmarcos/cloud-me-pvt-vault.git "$W/pvt"
  REL="Linux-Containers/$SVC/src/secrets.yaml"
  printf '%s: %s\n_credentials:\n  %s:\n    type: token\n    token: %s\n    note: "fleet token %s (engine id %s, audience %s, scopes %s, expires %s); minted by fleet-token-rotate run %s"\n' \
    "$KEY" "$VAL" "$KEY" "$VAL" "$TOKEN" "$TID" "$AUDIENCE" "$SCOPES" "$EXP_DATE" "${GITHUB_RUN_ID:-local}" > "$W/plain.yaml"
  mkdir -p "$W/pvt/$(dirname "$REL")"
  (cd "$W" && sops --encrypt --age "$RECIP" --input-type yaml --output-type yaml "$W/plain.yaml" > "$W/pvt/$REL")
  grep -q '^sops:' "$W/pvt/$REL" || { echo "::error::not encrypted"; exit 1; }
  if grep -qF "$VAL" "$W/pvt/$REL"; then echo "::error::plaintext leaked into the sealed file"; exit 1; fi
  GIT_SSH_COMMAND="ssh -i $HOME/.ssh/id_vault -o IdentitiesOnly=yes" \
    bash 1_cicd/src/scripts/vault-publish-encrypted.sh "$W/pvt" "$TOKEN: sealed fleet token $TID (expires $EXP_DATE) into $REL#$KEY (#2057, fleet-token-rotate run ${GITHUB_RUN_ID:-local})" "$REL"
  {
    echo "token_id=$TID"
    echo "expires=$EXP_DATE"
    if [ -n "${VAULT_WRITE_DEPLOY_KEY:-}" ]; then echo "pushed=true"; else echo "pushed=false"; fi
  } >> "${GITHUB_OUTPUT:-/dev/null}"
  ;;

verify)
  # (1) the deployed value is an active engine token of the declared name (value piped VM-side only)
  # shellcheck disable=SC2086
  WHICH="$(ssh $SSH_OPTS "$SVC_VM" "docker exec $SVC_CT printenv $KEY | docker exec -i -u 10001 $ENGINE_CT python3 /app/admin_cli.py which")"
  echo "deployed $KEY -> engine: $WHICH"
  TID="$(python3 -I -c 'import json,sys;d=json.loads(sys.argv[1]);print(d["id"] if d.get("name")==sys.argv[2] and d.get("status")=="active" else "")' "$WHICH" "$TOKEN")"
  [ -n "$TID" ] || { echo "::error::the $SVC_CT container does not run an active '$TOKEN' engine token (Ship the vault value first)"; exit 1; }

  # (2)-(4) HTTP checks from inside the router container, with the bearer it actually runs with
  # shellcheck disable=SC2086
  CODES="$(ssh $SSH_OPTS "$SVC_VM" "docker exec -e FA_URL=$FA_URL -e ROUTE_URL=$ROUTE_URL -e K=$KEY $SVC_CT node -e '
    const init = JSON.stringify({jsonrpc:\"2.0\",id:1,method:\"initialize\",params:{protocolVersion:\"2025-03-26\",capabilities:{},clientInfo:{name:\"fleet-token-rotate\",version:\"1\"}}});
    const call = (u, t) => fetch(u, {method:\"POST\", body: init, signal: AbortSignal.timeout(20000),
      headers:{\"Authorization\":\"Bearer \"+t, \"Content-Type\":\"application/json\", \"Accept\":\"application/json, text/event-stream\"}})
      .then(r => r.status, e => \"ERR:\" + (e.cause && e.cause.code || e.name));
    (async () => {
      const v = process.env[process.env.K] || \"\";
      const bad = \"ft_\" + require(\"crypto\").randomBytes(32).toString(\"base64url\");
      console.log([await call(process.env.FA_URL, v), await call(process.env.ROUTE_URL, v), await call(process.env.FA_URL, bad)].join(\" \"));
    })();'")"
  read -r FA ROUTE CONTROL <<< "$CODES"
  echo "forward_auth $FA_URL: $FA (want 200) | router public route $ROUTE_URL: $ROUTE (want 200) | unknown ft_: $CONTROL (want 401)"
  [ "$FA" = 200 ] && [ "$ROUTE" = 200 ] && [ "$CONTROL" = 401 ] || { echo "::error::verify failed; old tokens NOT revoked"; exit 1; }

  # (5) revoke every other active token of this name (the previous rotation's value)
  engine revoke-others --name "$TOKEN" --keep-id "$TID" --actor "$ACTOR" < /dev/null
  engine status --name "$TOKEN" < /dev/null
  echo "token_id=$TID" >> "${GITHUB_OUTPUT:-/dev/null}"
  ;;
*) echo "::error::PHASE must be mint or verify"; exit 2 ;;
esac
