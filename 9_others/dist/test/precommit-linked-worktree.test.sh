#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/precommit-linked-worktree.test.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2364: the pre-commit hook's regeneration must not see the hook's GIT_INDEX_FILE / GIT_DIR, or the git calls inside build.sh
# (engine clone, submodule update) write into the commit's index. Real hook, stub build.sh, temp repos; no network.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HOOK="$ROOT/_dotfiles/git/src/hooks/pre-commit"
FAILURES=0
ok()   { printf 'ok     %s\n' "$1"; }
fail() { printf 'FAIL   %s\n' "$1"; FAILURES=$((FAILURES + 1)); }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
unset GIT_INDEX_FILE GIT_DIR GIT_WORK_TREE SKIP_CONFIGS_REGEN
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

git init -q "$T/engine" && echo engine > "$T/engine/engine.sh" && git -C "$T/engine" add engine.sh && git -C "$T/engine" commit -qm engine

# run <name> <hook>: commit an engine input in a linked worktree; prints nothing, sets $rc, $got (committed) and $left (staged)
run() {
    local main="$T/$1" wt="$T/$1-wt"
    git init -q "$main"
    mkdir -p "$main/9_others" "$main/1_cicd/src" "$main/1_cicd/dist"
    # stands in for build.sh all: re-emits dist, and clones like deploy-dotfiles.sh does
    printf '%s\n' '#!/bin/sh' 'set -e' 'cp 1_cicd/src/engine.sh 1_cicd/dist/engine.sh' 't=$(mktemp -d)' \
        "git clone -q '$T/engine' \"\$t/c\"" 'rm -rf "$t"' > "$main/9_others/build.sh"
    chmod +x "$main/9_others/build.sh"
    echo v1 > "$main/1_cicd/src/engine.sh"; echo v1 > "$main/1_cicd/dist/engine.sh"; echo keep > "$main/keep"
    git -C "$main" add . && git -C "$main" commit -qm base
    git -C "$main" worktree add -q --detach "$wt"
    mkdir -p "$T/$1-hooks" && cp "$2" "$T/$1-hooks/pre-commit" && chmod +x "$T/$1-hooks/pre-commit"
    echo v2 > "$wt/1_cicd/src/engine.sh"; git -C "$wt" add 1_cicd/src/engine.sh
    git -C "$wt" -c core.hooksPath="$T/$1-hooks" commit -qm change >"$T/$1.log" 2>&1; rc=$?
    got="$(git -C "$wt" diff --name-only HEAD~1 HEAD 2>/dev/null | tr '\n' ' ')"
    left="$(git -C "$wt" diff --cached --name-only | tr '\n' ' ')"
    tree="$(git -C "$wt" ls-files | tr '\n' ' ')"
}
WANT="1_cicd/dist/engine.sh 1_cicd/src/engine.sh "
ALL="1_cicd/dist/engine.sh 1_cicd/src/engine.sh 9_others/build.sh keep "

run fixed "$HOOK"
{ [ "$rc" -eq 0 ] && [ "$got" = "$WANT" ] && [ -z "$left" ] && [ "$tree" = "$ALL" ]; } \
    && ok "linked worktree: the commit succeeds, holds the input and its regenerated output, the index is intact" \
    || { fail "rc=$rc committed=[$got] staged=[$left] index=[$tree]"; cat "$T/fixed.log"; }

sed 's/env -u GIT_INDEX_FILE -u GIT_DIR -u GIT_WORK_TREE SKIP_CONFIGS_REGEN=1/env SKIP_CONFIGS_REGEN=1/' "$HOOK" > "$T/mutant.hook"
cmp -s "$HOOK" "$T/mutant.hook" && fail "the mutant did not change the hook"
run mutant "$T/mutant.hook"
{ [ "$rc" -eq 0 ] && [ "$got" = "$WANT" ] && [ -z "$left" ] && [ "$tree" = "$ALL" ]; } \
    && fail "mutant (git env not cleared) stayed green" || ok "mutant (git env not cleared) goes red: rc=$rc"
cat "$T/mutant.log"; echo "  committed=[$got] staged=[$left]"

[ "$FAILURES" -eq 0 ] || exit 1
echo "all ok"
