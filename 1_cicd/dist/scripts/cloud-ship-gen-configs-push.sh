#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/scripts/cloud-ship-gen-configs-push.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# cloud-ship-gen-configs-push.sh — push the regenerated-dist commit to main even
# when main moved during the run.
#
# Run 51730178112 (2026-12-25): a commit landed while gen-configs was
# generating, the single `git push` was rejected (fetch first) and the run went
# red. On rejection: fetch, merge (never rebase), push again. The merge message
# carries [skip ci] like the commit it brings. A merge CONFLICT means another
# writer changed the same generated files: that stays a failure, never resolved
# by picking a side.
#
# Usage: cloud-ship-gen-configs-push.sh <merge message>   (in the checkout)
# Test: 9_others/test/test_gen_configs_push_race.sh
set -Eeuo pipefail
MSG="${1:?merge message required}"
TRIES="${GEN_PUSH_TRIES:-5}"
ID=(-c user.name=Claude -c user.email=noreply@anthropic.com)
for i in $(seq 1 "$TRIES"); do
  if git push origin HEAD:main; then exit 0; fi
  [ "$i" -lt "$TRIES" ] || break
  echo "::notice::push rejected (attempt $i/$TRIES): main moved, merging it"
  # the checkout is shallow: deepen so that the merge base is present
  git fetch -q --no-tags --deepen=200 origin main
  git "${ID[@]}" merge -q --no-edit -m "$MSG [skip ci]" FETCH_HEAD || {
    git merge --abort 2>/dev/null || true
    echo "::error::cannot merge the newer main into the regenerated dist (conflict)" >&2
    exit 1
  }
done
echo "::error::push still rejected after $TRIES attempts" >&2
exit 1
