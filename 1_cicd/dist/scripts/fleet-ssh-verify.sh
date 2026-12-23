#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/scripts/fleet-ssh-verify.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2220 fleet-ssh-verify: does the distributed FLEET_SSH_KEY reach exactly what the declaration says (plan cloud-me-pvt-tasks
# 4___ASSETS___/2220/plan.md s7)? Read-only: nothing is created on any remote.
#   fleet-ssh-verify.sh <github-actions-secrets.json> <fleet-ssh-pub.json>     key from the environment (FLEET_SSH_KEY)
#   key      the distributed private key has the committed fingerprint of `fleet-ci`
#   login    ssh -T git@github.com greets fleet_identity.login, and that login is not the owner
#   fleet    every repo of fleet_repos answers ls-remote (read) and a `push --dry-run` (write)
#   excluded every repo of fleet_excluded (the vault) refuses ls-remote as not found
# The plan's probe TAG is a dry run here on purpose: a pushed tag starts every `on: push` workflow that has no branches filter.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KNOWN_HOSTS="$HERE/fleet-github-known-hosts.conf"
DECL="${1:?usage: fleet-ssh-verify.sh <declaration.json> <fleet-ssh-pub.json>}" PUB="${2:?public key file}"
die() { echo "::error::fleet-ssh-verify: $*"; exit 1; }
[ -n "${FLEET_SSH_KEY:-}" ] || die "FLEET_SSH_KEY is not set (keygen, then github-secrets-sync, distribute it)"
[ -s "$KNOWN_HOSTS" ] || die "pinned host keys missing: $KNOWN_HOSTS"
[ -s "$DECL" ] && [ -s "$PUB" ] || die "declaration or public key file missing"

umask 077
W="$(mktemp -d -p "${FLEET_SIGNAL_SHM:-/dev/shm}" 2>/dev/null || mktemp -d)"
trap 'find "$W" -maxdepth 1 -type f -exec shred -u {} + 2>/dev/null; rm -rf "$W"' EXIT
printf '%s\n' "$FLEET_SSH_KEY" > "$W/id"
unset FLEET_SSH_KEY
SSH_OPTS="-i $W/id -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile=$KNOWN_HOSTS"
export GIT_SSH_COMMAND="ssh $SSH_OPTS" GIT_TERMINAL_PROMPT=0

# one line per fact: "login x", "fp SHA256:..", "fleet o/r", "excluded o/r"
python3 - "$DECL" "$PUB" > "$W/plan" <<'PY' || die "cannot read the declaration or the public key file"
import json, sys
d, p = (json.load(open(f)) for f in sys.argv[1:3])
print("login", d["fleet_identity"]["login"])
print("fp", next(k["fingerprint_sha256"] for k in p["keys"] if k["secret"] == "FLEET_SSH_KEY"))
assert d["fleet_repos"] and d["fleet_excluded"]
for r in d["fleet_repos"]:
    print("fleet", r)
for e in d["fleet_excluded"]:
    print("excluded", e["repo"])
PY
LOGIN="$(awk '$1=="login"{print $2}' "$W/plan")"; FP="$(awk '$1=="fp"{print $2}' "$W/plan")"
bad=0
no() { echo "::error::fleet-ssh-verify: $*"; bad=$((bad+1)); }

ssh-keygen -y -f "$W/id" > "$W/id.pub" 2>/dev/null || die "FLEET_SSH_KEY is not a usable private key"
[ "$(ssh-keygen -l -E sha256 -f "$W/id.pub" | awk '{print $2}')" = "$FP" ] \
  || no "the distributed key does not have the committed fleet-ci fingerprint $FP"

# GitHub exits 1 on a successful -T greeting: judge the text only
greet="$(ssh $SSH_OPTS -T git@github.com </dev/null 2>&1 | sed -n 's/^Hi \([^!]*\)!.*/\1/p' | head -1)"
[ -n "$greet" ] || die "github.com did not greet this key (is its public half on the account $LOGIN?)"
[ "$greet" = "$LOGIN" ] || no "the key belongs to '$greet', not to the declared machine user '$LOGIN'"

git init -q "$W/r" && git -C "$W/r" -c user.name=probe -c user.email=probe@invalid commit -q --allow-empty -m probe
probe="refs/tags/fleet-signal/_probe/$(date -u +%Y%m%dT%H%M%SZ)-verify"
n=0
while read -r kind repo; do
  url="git@github.com:$repo.git"
  case "$kind" in
    fleet)
      n=$((n+1))
      [ "${repo%/*}" != "$greet" ] || no "the key belongs to the owner of $repo, not to a machine user"
      git ls-remote "$url" refs/heads/main >/dev/null 2>"$W/err" </dev/null || { no "cannot read $repo"; continue; }
      git -C "$W/r" push -q --dry-run "$url" "HEAD:$probe" >/dev/null 2>"$W/err" </dev/null \
        || no "cannot push to $repo (invitation not accepted?)" ;;
    excluded)
      if git ls-remote "$url" >/dev/null 2>"$W/err" </dev/null; then
        no "$repo is excluded from the fleet but this key can read it"
      else
        grep -q "Repository not found" "$W/err" || no "$repo: inconclusive, the failure is not a refusal"
      fi ;;
  esac
done < "$W/plan"
echo "fleet-ssh-verify: login '$greet', $n fleet repo(s), $bad failure(s)"
[ "$bad" -eq 0 ]
