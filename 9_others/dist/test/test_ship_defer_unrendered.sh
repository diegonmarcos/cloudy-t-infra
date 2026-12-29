#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_ship_defer_unrendered.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2236: Ship leaves out the services the containers courier marked as not rendered yet.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd); s="$root/1_cicd/src/scripts/cloud-ship-detect-defer.sh"; fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2', want '$3'"; fail=1; fi; }
check "nothing deferred keeps all" "$(SHIP_CANDIDATES='a b' SHIP_DEFER='' bash "$s")" "a b"
check "a deferred service is left out" "$(SHIP_CANDIDATES='a b c ' SHIP_DEFER='b' bash "$s" 2>/dev/null)" "a c"
check "a name that only contains a deferred one stays" "$(SHIP_CANDIDATES='svc-a2 svc-a' SHIP_DEFER='svc-a' bash "$s" 2>/dev/null)" "svc-a2"
check "all deferred leaves nothing" "$(SHIP_CANDIDATES='a' SHIP_DEFER='a' bash "$s" 2>/dev/null)" ""
# Manual Ship at the tip while a render is pending: the same deferral, from the watermark.
u="$root/1_cicd/src/scripts/cloud-ship-detect-unrendered.sh"
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
g() { git -C "$t" -c user.name=t -c user.email=t@t "$@"; }
g init -q -b main
for x in svc-a svc-b infra-sec_caddy; do mkdir -p "$t/$x/src" "$t/$x/dist"; echo '{}' > "$t/$x/build.json"; echo '#!/bin/sh' > "$t/$x/build.sh"; echo 1 > "$t/$x/src/c"; echo 1 > "$t/$x/dist/c"; done
g add -A; g commit -qm base; g update-ref refs/courier/announced HEAD
manual() { SHIP_RENDER_PENDING=$1 bash "$u" "$t"; }
echo 2 > "$t/svc-a/src/c"; echo 2 > "$t/infra-sec_caddy/src/c"; g commit -qam "a: src"; a=$(g rev-parse HEAD)
check "src waiting for its render is deferred, the auth plane never" "$(manual 1)" "svc-a"
check "no render pending defers nothing" "$(manual 0)" ""
echo 2 > "$t/svc-b/src/c"; g commit -qam "b: src"
echo 2 > "$t/svc-a/dist/c"; g commit -qam "ci(render-dist): re-render svc-a/dist from ${a:0:12} [skip ci]"
check "the rendered service ships, the newer one waits" "$(manual 1)" "svc-b"
echo 3 > "$t/svc-a/src/c"; g commit -qam "a: src again"; a3=$(g rev-parse HEAD~0)
echo 9 > "$t/svc-a/dist/c"; g commit -qam "ci(render-dist): re-render svc-a/dist from ${a:0:12} [skip ci]"
check "a render from before the newest src does not cover it" "$(manual 2)" "svc-a svc-b"
echo 3 > "$t/svc-b/dist/c"; g commit -qam "b: dist by hand"
check "a later dist commit by hand covers it" "$(manual 1)" "svc-a"
echo 4 > "$t/svc-b/src/c"; g commit -qam "b: src, renders to the same dist"; b4=$(g rev-parse HEAD)
check "src newer than any render waits" "$(manual 1)" "svc-a svc-b"
g update-ref refs/courier/rendered/svc-b "$b4"
check "a render with no dist change covers it" "$(manual 1)" "svc-a"
echo 5 > "$t/svc-b/src/c"; g commit -qam "b: src after that render"
check "it does not cover what came after it" "$(manual 1)" "svc-a svc-b"
g update-ref refs/courier/announced HEAD
check "nothing past the watermark, nothing deferred" "$(manual 1)" ""
# The courier refs point at an orphan commit whose one file `sha` names the commit: same verdicts as a direct ref
orphan() { local blob tree; blob=$(printf '%s' "$2" | g hash-object -w --stdin); tree=$(printf '100644 blob %s\tsha\n' "$blob" | g mktree); g update-ref "$1" "$(g commit-tree -m w "$tree")"; }
o0=$(g rev-parse HEAD); echo 6 > "$t/svc-b/src/c"; g commit -qam "b: src under orphan refs"; o1=$(g rev-parse HEAD)
orphan refs/courier/announced "$o0"
check "an orphan-commit watermark is read" "$(manual 1)" "svc-b"
orphan refs/courier/rendered/svc-b "$o1"
check "an orphan-commit render marker covers" "$(manual 1)" ""
md=$(mktemp -d); mkdir "$md/scripts"; cp "$(dirname "$u")/../ship-auth-plane.json" "$md/"; sed 's|git -C "$repo" cat-file -p "$1:sha" 2>/dev/null \|\| ||' "$u" > "$md/scripts/u.sh"
check "the mutant that reads the ref as the commit itself is caught" "$(SHIP_RENDER_PENDING=1 bash "$md/scripts/u.sh" "$t")" ""
rm -rf "$md"
orphan refs/courier/rendered/svc-b "$o0"
check "an orphan-commit render marker older than the src does not cover" "$(manual 1)" "svc-b"
g update-ref -d refs/courier/rendered/svc-b
g update-ref refs/courier/announced HEAD
# #2217: a _shared change defers its consumers too; the consumer list comes from the checkout's courier-decide.sh
mkdir -p "$t/_shared" "$t/svc-c/src" "$t/svc-c/dist"; echo '{}' > "$t/svc-c/build.json"; echo '#!/bin/sh' > "$t/svc-c/build.sh"; echo 1 > "$t/svc-c/dist/c"
echo 1 > "$t/_shared/lib.nix"; echo 1 > "$t/_shared/notes.md"
# a stand-in with the real interface (`consumers <from> <to> [repo]`): svc-c and the auth-plane caddy consume lib.nix
cat > "$t/_shared/courier-decide.sh" <<'STUB'
#!/usr/bin/env bash
#          courier-decide.sh consumers <from> <to> [repo-dir]
[ "$1" = consumers ] || exit 2
git -C "$4" diff --name-only "$2" "$3" -- _shared/lib.nix | grep -q . && printf 'svc-c infra-sec_caddy'
exit 0
STUB
g add -A; g commit -qm "svc-c and _shared"; g update-ref refs/courier/announced HEAD
echo 2 > "$t/_shared/lib.nix"; g commit -qam "shared: lib"; l2=$(g rev-parse HEAD)
check "a _shared change defers its consumer, the auth plane never" "$(manual 1)" "svc-c"
check "a _shared change with no render pending defers nothing" "$(manual 0)" ""
echo 2 > "$t/_shared/notes.md"; g commit -qam "shared: notes"
check "a _shared path nothing consumes adds nothing" "$(manual 1)" "svc-c"
echo 2 > "$t/svc-c/dist/c"; g commit -qam "ci(render-dist): re-render svc-c/dist from ${l2:0:12} [skip ci]"
check "the consumer's render covers the _shared change" "$(manual 1)" ""
echo 3 > "$t/_shared/lib.nix"; g commit -qam "shared: lib again"; l3=$(g rev-parse HEAD)
check "a _shared change after that render waits again" "$(manual 1)" "svc-c"
echo 2 > "$t/svc-c/src/c"; g add -A; g commit -qm "c: src"; c2=$(g rev-parse HEAD)
g update-ref refs/courier/rendered/svc-c "$l3"
check "a render older than the consumer's own src change does not cover it" "$(manual 1)" "svc-c"
g update-ref refs/courier/rendered/svc-c "$c2"
check "a render covering both covers it" "$(manual 1)" ""
echo 4 > "$t/_shared/lib.nix"; g commit -qam "shared: lib 4"
g update-ref refs/courier/rendered/svc-c "$c2"
check "a src render older than the newest _shared change does not cover it" "$(manual 1)" "svc-c"
cp "$t/_shared/courier-decide.sh" "$t/stub.sh"; printf '#!/usr/bin/env bash\nexit 0\n' > "$t/_shared/courier-decide.sh"
check "a checkout without the consumers mode adds nothing" "$(manual 1)" ""
cp "$t/stub.sh" "$t/_shared/courier-decide.sh"; rm "$t/stub.sh"
# mutant: the script without the _shared consumers lets the consumer ship on a stale dist
md=$(mktemp -d); mkdir "$md/scripts"; cp "$(dirname "$u")/../ship-auth-plane.json" "$md/"; mut="$md/scripts/u.sh"; awk '/^declare -A shared_last/{skip=1} skip && /^fi$/{skip=0; print "declare -A shared_last=()"; next} !skip' "$u" > "$mut"
grep -q 'consumers "\$c\^"' "$mut" && { echo "FAIL the _shared mutant is not a mutant"; fail=1; }
check "the real script defers the consumer here" "$(manual 1)" "svc-c"
check "the mutant without _shared consumers is caught" "$(SHIP_RENDER_PENDING=1 bash "$mut" "$t")" ""
rm -rf "$md"
y="$root/1_cicd/src/cicd/ship.yml"
for want in 'SHIP_CP_DEFER: ${{ github.event.client_payload.defer }}' 'cloud-ship-detect-defer.sh' 'cloud-ship-detect-pending-tip.sh' 'SHIP_DEFER="${SHIP_CP_DEFER:-$UNRENDERED}"' 'ref: ${{ github.event.client_payload.after || needs.detect.outputs.containers_sha }}'; do
  grep -qF "$want" "$y" && echo "ok   ship.yml has $want" || { echo "FAIL ship.yml lacks $want"; fail=1; }
done
# push / workflow_run / manual: the run's checkout can predate the tip; the pending-tip script decides on origin's main
p="$root/1_cicd/src/scripts/cloud-ship-detect-pending-tip.sh"
w=$(mktemp -d); mkdir "$w/bin"
printf '#!/bin/sh\ncase "$*" in *status=in_progress*) echo "${FAKE_PENDING:-0}";; *) echo 0;; esac\n' > "$w/bin/gh"; chmod +x "$w/bin/gh"
git clone -q "$t" "$w/co"
tip() { FAKE_PENDING=$1 PATH="$w/bin:$PATH" bash "$p" "$w/co"; }
g update-ref refs/courier/announced HEAD
echo 7 > "$t/svc-a/src/c"; g commit -qam "a: src, not rendered"; a7=$(g rev-parse HEAD)
check "an unrendered newest commit is left to its render" "$(tip 1)" "svc-a"
check "the checkout moved to the tip it judged" "$(git -C "$w/co" rev-parse HEAD)" "$a7"
check "no render pending: nothing is left out, the drift guard decides" "$(tip 0)" ""
echo 7 > "$t/svc-a/dist/c"; g commit -qam "ci(render-dist): re-render svc-a/dist from ${a7:0:12} [skip ci]"
check "a render landed since the checkout is seen" "$(tip 1)" ""
# mutant: counting on the checkout as it was (no move to the tip) judges a stale commit
echo 8 > "$t/svc-a/src/c"; g commit -qam "a: src 8"; git -C "$w/co" fetch -q; git -C "$w/co" checkout -q --detach origin/main
echo 8 > "$t/svc-a/dist/c"; g commit -qam "ci(render-dist): re-render svc-a/dist from $(g rev-parse --short=12 HEAD) [skip ci]"
mkdir "$w/scripts"; cp "$u" "$(dirname "$u")/../ship-auth-plane.json" "$w/scripts/"; mv "$w/scripts/ship-auth-plane.json" "$w/"
grep -v ' checkout -q --detach ' "$p" > "$w/scripts/m.sh"
check "the mutant without the move to the tip is caught" "$(FAKE_PENDING=1 PATH="$w/bin:$PATH" bash "$w/scripts/m.sh" "$w/co")" "svc-a"
check "the real script sees that render" "$(tip 1)" ""
rm -rf "$w"
# a rendered commit whose dist/ is still not the render is not deferred, and the engine's drift guard turns it red
echo 9 > "$t/svc-a/src/c"; g commit -qam "a: src 9"
echo wrong > "$t/svc-a/dist/c"; g commit -qam "ci(render-dist): re-render svc-a/dist from $(g rev-parse --short=12 HEAD) [skip ci]"
check "a rendered commit is shipped, not deferred" "$(manual 1)" ""
verify=$(sed -n '/^step_verify_committed_dist() {/,/^}/p' "$root/1_cicd/src/scripts/cloud-ship-container-step-build-nix.sh")
guard() { CI=1 SERVICE_DIR="$t/svc-a" bash -c 'log(){ :; }; log_warn(){ :; }; log_error(){ :; }; get_config(){ :; }; eval "$1"; step_verify_committed_dist >/dev/null' _ "$verify" && echo green || echo red; }
check "dist equal to the render passes the guard" "$(guard)" "green"
echo right > "$t/svc-a/dist/c"
check "a rendered commit with a mismatching dist stays red" "$(guard)" "red"
g checkout -q -- svc-a/dist/c
# the drift guard itself is untouched: the engine still refuses a committed dist/ that is not the render
grep -rq 'step_verify_committed_dist' "$root/1_cicd/src" && echo "ok   the dist drift guard is still wired" || { echo "FAIL drift guard gone"; fail=1; }
exit $fail
