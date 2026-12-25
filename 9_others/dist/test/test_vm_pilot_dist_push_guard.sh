#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_vm_pilot_dist_push_guard.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# Guard (#2419): a vm-pilot source change cannot be pushed without its dist.
# 7863122f8, c30cb5508 and a2e73e90c reached main with source newer than the renders: the byte-equal tester ran only in CI,
# after the push. The pre-push hook now runs it on the pushed commit. This drives the real hook in a scratch repo, then a
# mutant of the hook without the call must let the same drifted push through.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"
[ -e "$ROOT/.git" ] || ROOT="$(cd "$ROOT/.." && pwd)"
HOOK="$ROOT/_dotfiles/git/src/hooks/pre-push"
fail=0; ok(){ echo "  ok   $1"; }; bad(){ echo "  FAIL $1"; fail=1; }
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
R="$T/repo"
g(){ git -C "$R" -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null "$@"; }
commit(){ g add -A && g commit -qm "$1" && g rev-parse HEAD; }
push(){ (cd "$R" && printf 'refs/heads/main %s refs/heads/main %s\n' "$2" "$3" | bash "$1" origin url >/dev/null 2>&1); }

git init -q -b main "$R"
M="$R/b_infra/_shared/vm-pilot/src/modules"
mkdir -p "$M/protection" "$R/9_others/test"
echo 'timeout 120 systemctl start docker.service' > "$M/protection/load-shedder.nix"
echo 'one' > "$M/protection/boot-start-declared.nix"
cp "$ROOT/9_others/test/test_vm_pilot_dist_byte_equal.sh" "$R/9_others/test/"
render(){
  for d in _shared/vm-pilot/dist/modules nixhm-sudo-{a,b,c,d}/dist/pilot; do
    rm -rf "$R/b_infra/$d"; mkdir -p "$R/b_infra/$d"; cp -a "$M/." "$R/b_infra/$d/"
  done
}
render; base=$(commit base)

echo two > "$M/protection/boot-start-declared.nix"; drift=$(commit "source only")
push "$HOOK" "$drift" "$base" && bad "a source change without its dist was pushed" || ok "source without dist refused"
render
push "$HOOK" "$drift" "$base" && bad "a rendered but uncommitted dist passed" || ok "rendered but uncommitted dist refused"
fixed=$(commit "with dist")
push "$HOOK" "$fixed" "$base" && ok "source with its dist passes" || bad "a matching push was refused"
echo x > "$R/other"; other=$(commit unrelated)
push "$HOOK" "$other" "$fixed" && ok "unrelated push passes" || bad "an unrelated push was refused"

echo "mutation: the hook without the call"
sed 's/bash "\$_vp" --rev "\$_loid" >&2/true/' "$HOOK" > "$T/mutant"
cmp -s "$HOOK" "$T/mutant" && bad "mutant equals the hook (the call moved)" || ok "mutant built"
push "$T/mutant" "$drift" "$base" && ok "mutant lets the drift through (the call is what refuses)" || bad "mutant still refused"

grep -q 'bash "\$_vp" --rev' "$ROOT/_dotfiles/git/dist/hooks/pre-push" && ok "the active hook (dist) carries the call" || bad "dist hook lacks the call"

[ "$fail" -eq 0 ] && echo PASS || { echo FAIL; exit 1; }
