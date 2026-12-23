#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_pre_push_sync.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# pre-push hook: it merges origin/main (never rebases) under the repo lock .git/agents.lock, leaves an open rebase or a busy
# lock alone, aborts a conflicting merge, and never leaves a shared clone stuck. Real git over temp repos, one mutant.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HOOK="${PRE_PUSH_HOOK:-$ROOT/_dotfiles/git/src/hooks/pre-push}"
LIB="$ROOT/.claude/hooks/c3/_git-sync.sh"
pass=0; fail=0; k=0
ck() { if eval "$2" >/dev/null 2>&1; then pass=$((pass+1)); echo "  ok   $1"; else fail=$((fail+1)); echo "  FAIL $1"; fi; }
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
export GIT_CONFIG_GLOBAL="$W/gitconfig" GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
git config --global init.defaultBranch main
stuck() { [ -e "$A/.git/rebase-merge" ] || [ -e "$A/.git/rebase-apply" ] || [ -e "$A/.git/MERGE_HEAD" ]; }
# fresh pair: $A runs the hook, $B pushed first; $1 = the file $B changes ($A always changes mine)
pair() {
  k=$((k+1)); O="$W/$k/o.git"; A="$W/$k/a"; B="$W/$k/b"
  git init -q --bare "$O"; git init -q "$A"; git -C "$A" remote add origin "$O"
  mkdir -p "$A/.claude/hooks/c3"; cp "$LIB" "$A/.claude/hooks/c3/"; echo base > "$A/mine"; echo base > "$A/other"
  git -C "$A" add -A; git -C "$A" commit -qm seed; git -C "$A" push -q origin main; git clone -q "$O" "$B"
  echo theirs > "$B/$1"; git -C "$B" commit -qam theirs; git -C "$B" push -q origin main
  echo ours > "$A/mine"; git -C "$A" commit -qam ours
}
hook() { (cd "$A" && echo "refs/heads/main $(git rev-parse HEAD) refs/heads/main 0" | bash "$HOOK" 2>&1); }

pair other; echo dirty > "$A/untracked"; o="$(hook)"; rc=$?
ck "diverged: exit 0, origin/main merged, no rebase" '[ $rc = 0 ] && [ "$(git -C "$A" rev-list --merges --count HEAD)" = 1 ] && git -C "$A" merge-base --is-ancestor origin/main HEAD && ! stuck'
ck "diverged: says to push again, the next push goes through" 'printf "%s" "$o" | grep -q "push again" && git -C "$A" push -q origin main'
pair mine; t="$(git -C "$A" rev-parse HEAD)"; o="$(hook)"; rc=$?
ck "conflict: exit 0, merge aborted, commit kept, nothing stuck" '[ $rc = 0 ] && printf "%s" "$o" | grep -q "merge aborted" && [ "$(git -C "$A" rev-parse HEAD)" = "$t" ] && ! stuck && [ -z "$(git -C "$A" status --porcelain)" ]'
pair other; echo local-edit > "$A/other"; t="$(git -C "$A" rev-parse HEAD)"; o="$(hook)"
ck "dirty file in the way: not merged, not stashed, edit kept" '[ "$(git -C "$A" rev-parse HEAD)" = "$t" ] && [ "$(cat "$A/other")" = local-edit ] && [ -z "$(git -C "$A" stash list)" ] && ! stuck'
pair other; mkdir "$A/.git/rebase-merge"; t="$(git -C "$A" rev-parse HEAD)"; o="$(hook)"; rc=$?
ck "open rebase: exit 0, untouched" '[ $rc = 0 ] && printf "%s" "$o" | grep -q "rebase-merge exists" && [ "$(git -C "$A" rev-parse HEAD)" = "$t" ] && [ -z "$(ls -A "$A/.git/rebase-merge")" ]'
pair other; t="$(git -C "$A" rev-parse HEAD)"
exec 8>>"$A/.git/agents.lock"; flock 8; o="$(C3_GIT_LOCK_WAIT=1 hook 8>&-)"; rc=$?; exec 8>&-
ck "lock held by someone else: exit 0, nothing written" '[ $rc = 0 ] && printf "%s" "$o" | grep -q "lock not acquired" && [ "$(git -C "$A" rev-parse HEAD)" = "$t" ]'
pair other
exec 8>>"$A/.git/agents.lock"; flock 8; o="$(C3_GIT_LOCK_WAIT=1 hook)"; exec 8>&-
ck "lock held by the caller (git push inside flock): merged, no self-deadlock" 'git -C "$A" merge-base --is-ancestor origin/main HEAD'

if [ -z "${PRE_PUSH_HOOK:-}" ]; then
  sed 's/^  gs_merge && .*/  git pull -q --rebase origin main/' "$HOOK" > "$W/mutant"
  m="$(PRE_PUSH_HOOK="$W/mutant" bash "$0" 2>&1)"
  ck "mutant pull --rebase is caught" 'printf "%s" "$m" | grep -q "FAIL diverged"'
fi
echo "pre-push sync: $pass passed, $fail failed"
[ "$fail" = 0 ]
