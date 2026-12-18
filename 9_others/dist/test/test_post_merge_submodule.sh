#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_post_merge_submodule.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# post-merge hook (#2166, 2026-12-18): it must NEVER rebase a submodule. A submodule with local commits (or mid-rebase) is skipped with a
# warning; a clean one is checked out at the commit the parent pins. Real git over temp repos; one mutation per rule.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HOOK="$ROOT/_dotfiles/git/src/hooks/post-merge"
pass=0; fail=0
ck() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "  ok   $1"; else fail=$((fail+1)); echo "  FAIL $1 (want '$3', got '$2')"; fi; }
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
export GIT_CONFIG_GLOBAL="$W/gitconfig" GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
git config --global protocol.file.allow always; git config --global init.defaultBranch main
G() { git -c advice.detachedHead=false "$@"; }

# fixture: upstream sub repo with 2 commits, a parent pinning the FIRST, a clone of the parent
setup() { # $1 = hook file
  rm -rf "$W/up" "$W/par" "$W/cl"
  git init -q "$W/up"; echo 1 > "$W/up/f"; git -C "$W/up" add f; git -C "$W/up" commit -qm one
  C1=$(git -C "$W/up" rev-parse HEAD); echo 2 > "$W/up/f"; git -C "$W/up" commit -qam two; C2=$(git -C "$W/up" rev-parse HEAD)
  git init -q "$W/par"; G -C "$W/par" submodule add -q "$W/up" sub; git -C "$W/par" -C sub checkout -q "$C1"
  git -C "$W/par" add -A; git -C "$W/par" commit -qm pin
  G clone -q --recurse-submodules "$W/par" "$W/cl"; HK="$1"
}
run_hook() { (cd "$W/cl" && bash "$HK" 2>&1); }
head_of() { git -C "$W/cl/sub" rev-parse HEAD; }

setup "$HOOK"
# 1. clean submodule, pin is C1 while upstream has C2: stays at the pin (no --remote)
git -C "$W/cl/sub" checkout -q "$C1"; run_hook >/dev/null
ck "clean submodule stays at the pinned commit (no --remote)" "$(head_of)" "$C1"
# 2. local commit in the submodule: untouched, no rebase state, warning printed
git -C "$W/cl/sub" checkout -q -b work; echo x > "$W/cl/sub/g"; git -C "$W/cl/sub" add g; git -C "$W/cl/sub" commit -qm local; L=$(head_of)
out=$(run_hook ""); ck "submodule with local commits keeps its HEAD" "$(head_of)" "$L"
ck "warns about the skipped submodule" "$(printf '%s' "$out" | grep -c 'has local commits: skipped')" 1
gd=$(git -C "$W/cl/sub" rev-parse --git-dir); case "$gd" in /*) ;; *) gd="$W/cl/sub/$gd" ;; esac
ck "no rebase state left in the submodule" "$([ -d "$gd/rebase-merge" ] || [ -d "$gd/rebase-apply" ] && echo yes || echo no)" no
ck "no rebase state left in the parent" "$([ -d "$W/cl/.git/rebase-merge" ] && echo yes || echo no)" no
# 3. mid-rebase submodule: skipped
mkdir -p "$gd/rebase-merge"; out=$(run_hook); ck "mid-rebase submodule is skipped with a warning" "$(printf '%s' "$out" | grep -c 'mid-rebase')" 1; rmdir "$gd/rebase-merge"
ck "the hook never fails the merge" "$(cd "$W/cl" && bash "$HOOK" >/dev/null 2>&1; echo $?)" 0
# the same rule in pre-push and post-checkout (they carried the same --remote --rebase line)
for h in pre-push post-checkout; do
  ck "$h source has no --remote --rebase" "$(grep -c -e '--remote --rebase' "$ROOT/_dotfiles/git/src/hooks/$h")" 0
  setup "$ROOT/_dotfiles/git/src/hooks/$h"
  git -C "$W/cl/sub" checkout -q -b work; echo x > "$W/cl/sub/g"; git -C "$W/cl/sub" add g; git -C "$W/cl/sub" commit -qm local; L=$(head_of)
  (cd "$W/cl" && bash "$HK" a b 1 origin >/dev/null 2>&1 </dev/null); ck "$h keeps a submodule with local commits" "$(head_of)" "$L"
done

# mutations: each must be caught by the checks above
mut() { # $1 desc, $2 sed, $3 check fn name
  sed "$2" "$HOOK" > "$W/mut-hook"; setup "$W/mut-hook"
  git -C "$W/cl/sub" checkout -q -b work; echo x > "$W/cl/sub/g"; git -C "$W/cl/sub" add g; git -C "$W/cl/sub" commit -qm local; L=$(head_of)
  run_hook >/dev/null; ck "mutation: $1 is caught" "$([ "$(head_of)" = "$L" ] && echo kept || echo changed)" changed
}
mut "rebasing onto upstream" 's#git submodule update --init --recursive -- "\$_sm"#git submodule update --init --recursive --remote --rebase -- "$_sm"#; s#-n "\$(_g rev-list -n 1 HEAD --not --remotes 2>/dev/null)"#-n ""#'
mut "no local-commit guard (pinned checkout over local work)" 's#-n "\$(_g rev-list -n 1 HEAD --not --remotes 2>/dev/null)"#-n ""#'
echo "post-merge submodule: passed $pass, failed $fail"; [ "$fail" = 0 ]
