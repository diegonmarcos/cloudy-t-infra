#!/usr/bin/env bash
# #569 — every repo carries the SAME dotfiles, from ONE declaration.
#
# Part 1 (always): the emitter/guard deploy-dotfiles-fleet.sh against a fixture
#   fleet — a repo that is in sync, one with a stale .mcp.json SYMLINK, a
#   drifted .claude file, a stale module copy, a repo with no module, and an
#   absent repo. Asserts --check goes RED on each, the emit repairs them, and a
#   second --check goes GREEN. Mutation-proven: make `sync` never report drift
#   and cases C1-C4 go red.
# Part 2 (always): the REAL manifest + dist are coherent — fleet lists real repos,
#   the .mcp.json we ship is the deriver's output and names every fleet server.
# Part 3 (CI, or FLEET_LIVE=1): the real fleet, fetched from GitHub (public repos
#   only) or read from $CLOUD_GIT_BASE, must have zero drift.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
FLEET="$ROOT/9_others/src/deploy-dotfiles-fleet.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "PASS $1"; }
bad() { fail=$((fail+1)); echo "FAIL $1"; }
expect() { # expect <name> <want-exit> <grep-pattern-or-""> -- cmd...
    local name="$1" want="$2" pat="$3"; shift 4
    local out rc; out="$("$@" 2>&1)"; rc=$?
    if [ "$rc" != "$want" ]; then bad "$name (exit $rc, want $want)"; echo "$out" | sed 's/^/    /'; return; fi
    if [ -n "$pat" ] && ! grep -Eq "$pat" <<<"$out"; then bad "$name (output lacks /$pat/)"; echo "$out" | sed 's/^/    /'; return; fi
    ok "$name"
}

# ── fixture ────────────────────────────────────────────────────────────────
S="$T/src"; D="$T/dist"; B="$T/base"
mkdir -p "$S" "$D/claude" "$D/vscode" "$D/root" "$B"
printf '#!/bin/sh\necho hdr\n' > "$D/claude/helper.sh"; chmod +x "$D/claude/helper.sh"
echo '{"a":1}' > "$D/vscode/settings.json"
echo '{"mcpServers":{"x":{}}}' > "$D/root/mcp.json"; echo "keys: []" > "$D/root/sops.yaml"   # per-repo file that must NOT be mirrored
cat > "$S/manifest.json" <<'J'
{"targets":{"claude":".claude","vscode":".vscode"},
 "root_targets":{"mcp.json":".mcp.json","sops.yaml":".sops.yaml"},
 "fleet":{"repos":[{"dir":"r-ok"},{"dir":"r-bad"},{"dir":"r-none"},{"dir":"r-ghost"},
   {"dir":"r-src","sources":{"prefix":"assets/cfg","map":{".mcp.json":"mcp.json",".claude":"claude"}}}],
          "root_files":["mcp.json"],
          "module_mirrors":[{"from":"root","to":"_dotfiles/apps/src/root","only":["mcp.json"]}]}}
J
# r-ok: everything in sync
mkdir -p "$B/r-ok/.claude" "$B/r-ok/.vscode"
cp -p "$D/claude/helper.sh" "$B/r-ok/.claude/"; cp "$D/vscode/settings.json" "$B/r-ok/.vscode/"; cp "$D/root/mcp.json" "$B/r-ok/.mcp.json"
# r-bad: .mcp.json is a dangling symlink, .claude file drifted, .vscode absent, stale module copy
mkdir -p "$B/r-bad/.claude" "$B/r-bad/_dotfiles/apps/src/root"
ln -s /home/nobody/.mcp.json "$B/r-bad/.mcp.json"
echo stale > "$B/r-bad/.claude/helper.sh"
echo '{"mcpServers":{}}' > "$B/r-bad/_dotfiles/apps/src/root/mcp.json"
# r-none: bare repo (the cloud-data-my-ai-memory case) — no dotfiles, no module
mkdir -p "$B/r-none"
# r-ghost: not checked out at all
# r-src: generates its root dotfiles from assets/cfg (the cloud-data-my-ai-memory case) — sources are stale
mkdir -p "$B/r-src/assets/cfg/claude"; echo old > "$B/r-src/assets/cfg/mcp.json"; echo old > "$B/r-src/assets/cfg/claude/helper.sh"

# r-ok also holds a generated file whose banner names ANOTHER renderer: same body = in sync (cloud-me-pub-stack's leak-scan.yml case)
printf '# ╔══╗\n# ║ Source : a/src.yml\n# ║ Engine : a/engine.sh\n# ╚══╝\nname: x\non: push\n' > "$D/claude/gen.yml"
printf '# ╔══╗\n# ║ Source : b/own.yml\n# ║ Engine : b/own-engine.sh\n# ╚══╝\nname: x\non: push\n' > "$B/r-ok/.claude/gen.yml"

run() { sh "$FLEET" "$@" "$S" "$D" "$B"; }

expect C1 1 'SYMLINK.*r-bad.*\.mcp\.json'            -- run --check
c1b=$(run --check 2>&1); if grep -q 'r-ok' <<<"$c1b"; then bad "C1b a copy that differs only in its generated banner is DRIFT"; else ok "C1b a copy that differs only in its generated banner is in sync"; fi
echo 'on: pull_request' >> "$B/r-ok/.claude/gen.yml"
c1c=$(run --check 2>&1); if grep -Eq 'DRIFT.*r-ok.*\.claude/gen\.yml' <<<"$c1c"; then ok "C1c mutation: a real body change under another banner is still DRIFT"; else bad "C1c a body change was hidden by the banner rule"; fi
cp -p "$D/claude/gen.yml" "$B/r-ok/.claude/gen.yml"
expect C2 1 'DRIFT.*r-bad.*\.claude/helper\.sh'      -- run --check
expect C3 1 'DRIFT.*r-bad.*_dotfiles/apps/src/root/mcp\.json' -- run --check
expect C4 1 'MISSING.*r-none.*\.mcp\.json'           -- run --check
expect C4b 1 'MISSING.*r-src.*assets/cfg/claude/helper\.sh|DRIFT.*r-src.*assets/cfg/claude/helper\.sh' -- run --check
expect C4c 1 'DRIFT.*r-src.*assets/cfg/mcp\.json' -- run --check
expect C5 0 'ABSENT.*r-ghost' -- run
expect C5b 0 'fleet dotfiles: 4 repo\(s\) checked, 1 absent, 0 drifted' -- run --check
cmp -s "$D/root/mcp.json" "$B/r-src/assets/cfg/mcp.json" && cmp -s "$D/claude/helper.sh" "$B/r-src/assets/cfg/claude/helper.sh" && [ ! -e "$B/r-src/assets/cfg/vscode" ] && ok "C5c fleet files also land in the repo's own dotfile SOURCE (mapped paths only)" || bad "C5c source tree not updated"
[ ! -e "$B/r-none/_dotfiles/apps" ] && ok "C6 module copy never created where the repo has no module" || bad "C6 created _dotfiles/apps in r-none"
[ -f "$B/r-bad/.mcp.json" ] && [ ! -L "$B/r-bad/.mcp.json" ] && cmp -s "$D/root/mcp.json" "$B/r-bad/.mcp.json" && ok "C7 symlink replaced by a real, identical file" || bad "C7 symlink not replaced"
[ ! -e "$B/r-bad/_dotfiles/apps/src/root/sops.yaml" ] && ok "C6b per-repo sops.yaml is never mirrored (only: [mcp.json])" || bad "C6b sops.yaml leaked into a module copy"
[ -x "$B/r-none/.claude/helper.sh" ] && ok "C8 exec bit survives the emit" || bad "C8 exec bit lost"
expect C9 1 'FAIL: --require-all' -- run --require-all --check
echo '{"targets":{}}' > "$S/manifest.json"
expect C10 1 'no fleet.repos' -- run --check

# C11: the CI fetcher must fetch a public repo that has NO ci_skip. Its TSV used
# an empty field for "no skip"; read with IFS=<tab> collapses it, the path list
# slid into `skip`, and every public repo was reported "ci_skip" — L1 checked
# 0 repos and passed for weeks. git is stubbed: no network.
mkdir -p "$T/stub"; printf '#!/bin/sh\n[ "$1" = clone ] && for a; do d="$a"; done && mkdir -p "$d"; exit 0\n' > "$T/stub/git"; chmod +x "$T/stub/git"
echo '{"targets":{"claude":".claude"},"root_targets":{},"fleet":{"repos":[{"dir":"p1","github":"p1","private":false},{"dir":"p2","github":"p2","private":false,"ci_skip":"why"},{"dir":"v","github":"v","private":true}]}}' > "$S/manifest.json"
out="$(PATH="$T/stub:$PATH" sh "$ROOT/9_others/src/fetch-fleet-public.sh" "$S/manifest.json" "$T/fetched" 2>&1)"
grep -q 'p1 fetched' <<<"$out" && grep -q 'p2 skipped (ci_skip' <<<"$out" && grep -q 'v skipped (private' <<<"$out" && ok "C11 fetcher: public→fetched, ci_skip→skipped, private→skipped" || { bad "C11 fetcher misclassifies repos"; echo "$out" | sed 's/^/    /'; }

# C12 (#760): scope "public" — a repo that owns its own .claude/.mcp.json and
# module copy (cloud-me-pub-stack) takes ONLY the public gates, and the CI
# fetcher asks GitHub for only those paths.
P="$T/pub"; mkdir -p "$P/src" "$P/dist/claude" "$P/dist/githooks" "$P/dist/root" "$P/base/pp/.claude" "$P/base/pp/_dotfiles/apps/src/root"
echo shared > "$P/dist/claude/helper.sh"; echo gate > "$P/dist/githooks/history-gate"; echo '{"shared":1}' > "$P/dist/root/mcp.json"
echo own > "$P/base/pp/.claude/helper.sh"; echo '{"own":1}' > "$P/base/pp/_dotfiles/apps/src/root/mcp.json"
cat > "$P/src/manifest.json" <<'J'
{"targets":{"claude":".claude"},"root_targets":{"mcp.json":".mcp.json"},"public_targets":{"githooks":".githooks"},
 "fleet":{"repos":[{"dir":"pp","github":"pp","private":false,"scope":"public"}],"root_files":["mcp.json"],
          "module_mirrors":[{"from":"root","to":"_dotfiles/apps/src/root","only":["mcp.json"]}]}}
J
git init -q "$P/base/pp"
sh "$FLEET" "$P/src" "$P/dist" "$P/base" >/dev/null 2>&1
[ "$(cat "$P/base/pp/.githooks/history-gate" 2>/dev/null)" = gate ] && ok "C12a scope public: public gate emitted" || bad "C12a scope public: gate not emitted"
[ "$(cat "$P/base/pp/.claude/helper.sh")" = own ] && [ ! -e "$P/base/pp/.mcp.json" ] && [ "$(cat "$P/base/pp/_dotfiles/apps/src/root/mcp.json")" = '{"own":1}' ] \
    && ok "C12b scope public: own .claude, .mcp.json and module copy untouched" || bad "C12b scope public: shared dotfiles overwrote the repo's own"
printf '#!/bin/sh\necho "$*" >> "%s/gitargs"\n[ "$1" = clone ] && for a; do d="$a"; done && mkdir -p "$d"; exit 0\n' "$P" > "$T/stub/git"
PATH="$T/stub:$PATH" sh "$ROOT/9_others/src/fetch-fleet-public.sh" "$P/src/manifest.json" "$P/fetched" >/dev/null 2>&1
sp=$(grep 'sparse-checkout set' "$P/gitargs" 2>/dev/null)
grep -q '/.githooks/' <<<"$sp" && ! grep -qE '/\.claude/|/\.mcp\.json|_dotfiles/apps' <<<"$sp" && ok "C12c fetcher: scope public fetches only the public paths" || { bad "C12c fetcher paths wrong"; echo "    $sp"; }

# C13: fleet.out_of_scope.github_prefixes — a z-archived_* repo is never expected, whether the
# emitter/guard (--check) or the CI fetcher reads it. One declaration, no one-off exclusion.
O="$T/oos"; mkdir -p "$O/src" "$O/dist/claude" "$O/base/r-live" "$O/base/z-archived_old"
echo hdr > "$O/dist/claude/helper.sh"; cp "$O/dist/claude/helper.sh" "$O/base/r-live/"; mkdir -p "$O/base/r-live/.claude"; mv "$O/base/r-live/helper.sh" "$O/base/r-live/.claude/"
cat > "$O/src/manifest.json" <<'J'
{"targets":{"claude":".claude"},"root_targets":{},
 "fleet":{"out_of_scope":{"github_prefixes":["z-archived_"]},
  "repos":[{"dir":"r-live","github":"r-live","private":false},{"dir":"z-archived_old","github":"z-archived_old","private":false}]}}
J
expect C13a 0 'fleet dotfiles: 1 repo\(s\) checked, 0 absent, 0 drifted' -- sh "$FLEET" --check "$O/src" "$O/dist" "$O/base"
expect C13b 0 'z-archived_old out of scope' -- sh "$FLEET" --check "$O/src" "$O/dist" "$O/base"
printf '#!/bin/sh\necho "$*" >> "%s/gitargs"\n[ "$1" = clone ] && for a; do d="$a"; done && mkdir -p "$d"; exit 0\n' "$O" > "$T/stub/git"
out="$(PATH="$T/stub:$PATH" sh "$ROOT/9_others/src/fetch-fleet-public.sh" "$O/src/manifest.json" "$O/fetched" 2>&1)"
grep -q 'r-live fetched' <<<"$out" && ! grep -q 'z-archived_old' <<<"$out" && ! grep -q 'z-archived_old' "$O/gitargs" && ok "C13c fetcher never fetches an out-of-scope repo" || { bad "C13c fetcher touched an out-of-scope repo"; echo "$out" | sed 's/^/    /'; }

# C14: `build.sh fleet-check` is read-only: a drifted clone stays byte for byte as it was, and the run is red. It once ran the
# emitter without --check and overwrote the hooks of 11 shared clones. A mutant without --check must write (the case can fail).
ro() { # ro <build.sh> -> "<exit>:<kept|written>"
  local d="$T/ro"; rm -rf "$d"; mkdir -p "$d/git/cloud-me-pub-stack/.githooks"
  echo local-edit > "$d/git/cloud-me-pub-stack/.githooks/history-gate"
  CLOUD_GIT_BASE="$d/git" bash "$1" fleet-check >/dev/null 2>&1; local rc=$?
  [ "$(cat "$d/git/cloud-me-pub-stack/.githooks/history-gate")" = local-edit ] && echo "$rc:kept" || echo "$rc:written"
}
got="$(ro "$ROOT/9_others/build.sh")"
case "$got" in 0:*|*:written) bad "C14a fleet-check must be red and write nothing on drift (got $got)" ;; *) ok "C14a fleet-check is red on drift and writes nothing" ;; esac
MUT="$ROOT/9_others/.fleet-check-mutant.$$.sh"
sed 's/do_fleet_check --check "\$@"/do_fleet_check "$@"/' "$ROOT/9_others/build.sh" > "$MUT"
got="$(ro "$MUT")"; rm -f "$MUT"
case "$got" in *:written) ok "C14b mutant without --check writes the clone" ;; *) bad "C14b mutant without --check wrote nothing ($got): C14a proves nothing" ;; esac

# C15 (#2530): private_targets — a repo declared private:true takes the key gate from src/private/, a public one never does.
K="$T/kg"; mkdir -p "$K/src/private" "$K/dist" "$K/base/priv" "$K/base/pub"; echo 'name: Key gate' > "$K/src/private/key-gate.yml"
cat > "$K/src/manifest.json" <<'J'
{"targets":{},"root_targets":{},"private_targets":{"key-gate.yml":".github/workflows/key-gate.yml"},
 "fleet":{"repos":[{"dir":"priv","github":"priv","private":true},{"dir":"pub","github":"pub","private":false}]}}
J
expect C15a 1 'MISSING.*priv.*key-gate\.yml' -- sh "$FLEET" --check "$K/src" "$K/dist" "$K/base"
sh "$FLEET" "$K/src" "$K/dist" "$K/base" >/dev/null 2>&1
cmp -s "$K/src/private/key-gate.yml" "$K/base/priv/.github/workflows/key-gate.yml" && [ ! -e "$K/base/pub/.github" ] && ok "C15b key gate emitted into the private repo only" || bad "C15b key gate emit wrong"
jq -e '.private_targets["key-gate.yml"]==".github/workflows/key-gate.yml"' "$ROOT/_dotfiles/apps/src/manifest.json" >/dev/null && ok "C15c the real manifest declares the key gate" || bad "C15c key gate not declared"
# C15d: the shipped scanner itself, cut out of the workflow, goes red on a planted key and green on a clean push.
sed -n '/# BEGIN key-gate.sh/,/# END key-gate.sh/p' "$ROOT/_dotfiles/apps/src/private/key-gate.yml" | sed 's/^          //' > "$K/kg.sh"
git init -q "$K/r"; kg() { git -c user.name=t -c user.email=t@invalid -c commit.gpgsign=false -C "$K/r" "$@"; }
kg commit -q --allow-empty -m base
( cd "$K/r" && bash "$K/kg.sh" ) >/dev/null 2>&1 && ok "C15d key gate green on a clean push (self-test included)" || bad "C15d key gate red on a clean push"
printf 'K=gh%s_%.36s\n' p "$(printf '%040d' 0)" > "$K/r/leak.env"; kg add leak.env; kg commit -q -m leak
( cd "$K/r" && bash "$K/kg.sh" ) >/dev/null 2>&1 && bad "C15e key gate missed a planted key" || ok "C15e key gate RED on a planted key"
# C15f mutant: without the github rule the self-test must fail.
grep -v '^github ghp_' "$K/kg.sh" > "$K/mut.sh"; kg rm -q leak.env; kg commit -q -m clean
( cd "$K/r" && bash "$K/mut.sh" ) >/dev/null 2>&1 && bad "C15f mutant without a rule passed" || ok "C15f mutant without a rule fails the self-test"

# C15g: a repo's declared runner and extra source paths.
echo '    runs-on: ubuntu-latest' > "$K/src/private/key-gate.yml"
sed -i 's|{"dir":"priv","github":"priv","private":true}|{"dir":"priv","github":"priv","private":true,"key_gate":{"runner":"[self-hosted, x]","also":["src/key-gate.yml"]}}|' "$K/src/manifest.json"
sh "$FLEET" "$K/src" "$K/dist" "$K/base" >/dev/null 2>&1
[ "$(cat "$K/base/priv/.github/workflows/key-gate.yml")" = '    runs-on: [self-hosted, x]' ] && [ "$(cat "$K/base/priv/src/key-gate.yml")" = '    runs-on: [self-hosted, x]' ] \
    && sh "$FLEET" --check "$K/src" "$K/dist" "$K/base" >/dev/null 2>&1 && ok "C15g declared runner and extra paths are emitted and checked" || bad "C15g runner/also not honoured"

# ── part 2: the real declaration ───────────────────────────────────────────
M="$ROOT/_dotfiles/apps/src/manifest.json"
n=$(jq '.fleet.repos|length' "$M"); u=$(jq '[.fleet.repos[].dir]|unique|length' "$M")
[ "$n" -gt 1 ] && [ "$n" = "$u" ] && ok "R1 fleet lists $n distinct repos" || bad "R1 fleet repos missing/duplicated ($n/$u)"
# R6: no repo in the real fleet is out of scope by the declared prefixes (archived repos are dismissed).
oos=$(jq -r --slurpfile m "$M" '($m[0].fleet.out_of_scope.github_prefixes // []) as $p | [.fleet.repos[] | select(.github as $g | $p | any(. as $x | $g | startswith($x)))] | map(.dir) | join(",")' "$M")
np=$(jq '.fleet.out_of_scope.github_prefixes // [] | length' "$M")
[ "$np" -ge 1 ] && [ -z "$oos" ] && ok "R6 fleet declares out_of_scope prefixes and lists no out-of-scope repo" || bad "R6 out-of-scope prefixes missing ($np) or fleet lists: $oos"
# #1224: the inventory is the CLOUD family only; fleet targets of other families are listed explicitly.
NONCLOUD_OK='["Projects-___","CG-___","Capital-___","HardTech-___","DuckPeng-___","diegonmarcos.github.io","CG-galaxy-gaia","CG-unity"]'
missing=$(jq -r --argjson nc "$NONCLOUD_OK" --slurpfile g "$ROOT/1_cloud-configs/src/inputs/github-repos.json" '[.fleet.repos[].github] - [$g[0].repos[].name] - $nc | join(",")' "$M")
[ -z "$missing" ] && ok "R2 every fleet repo exists on GitHub" || bad "R2 not on GitHub: $missing"
# R4 (owner decision, #1197): the shipped default MCP tier is the DECLARED default
# (mcp-policy.json .tiers.default in the claude config SoT, cloud-u-linux) so the default context stays
# <= 20k tokens; every other server is an opt-in tier. Assert shipped == declared, so drift in EITHER direction fails.
POL=""
for c in "${CLAUDE_SOT_DIR:-/nonexistent}" "$ROOT/../cloud-u-linux/da_my-ai/data/claude" "$HOME/git/cloud-u-linux/da_my-ai/data/claude"; do
    [ -f "$c/mcp-policy.json" ] && { POL="$c/mcp-policy.json"; break; }
done
if [ -z "$POL" ] && git clone -q --depth 1 https://github.com/diegonmarcos/cloudy-u-linux.git "$T/cul" 2>/dev/null; then POL="$T/cul/da_my-ai/data/claude/mcp-policy.json"; fi
# R3: the shipped .mcp.json IS the deriver's output (dist/mcp.project.json: the default tier) PLUS the opt-in
# servers the engine merges from the derived catalog (dist/mcp.optin.json) for every name in mcp-policy.json
# tiers.opt-in while tiers.opt_in_everywhere is true (owner decision 2026-11-04: every repo carries the whole
# fleet). Compared byte-for-byte as JSON (sorted keys), never loosened to a key-name check.
SHIPPED="$ROOT/_dotfiles/apps/dist/dotfiles/root/mcp.json"
# #2110 router only: when the policy declares .router.only, the shipped registry is exactly the router entry the engine
# renders from the policy (every other server is reached through it), not the deriver's tiers.
ROUTER_ONLY=no; [ -n "$POL" ] && [ -f "$POL" ] && [ "$(jq -r '.router.only // false' "$POL")" = true ] && ROUTER_ONLY=yes
if [ "$ROUTER_ONLY" = yes ]; then
    if jq -S -e --slurpfile pol "$POL" '.mcpServers == {($pol[0].router.server): $pol[0].router.entry}' "$SHIPPED" >/dev/null; then
        ok "R3 shipped .mcp.json IS the router entry mcp-policy.json .router declares (router only, #2110)"
    else
        bad "R3 $SHIPPED differs from the router entry in mcp-policy.json .router (router only) — run build.sh dotfiles"
    fi
elif [ -n "$POL" ] && [ -f "$POL" ]; then
    if jq -S -e --slurpfile o "$ROOT/1_cloud-configs/dist/mcp.optin.json" --slurpfile pol "$POL" --slurpfile sh "$SHIPPED" \
        '(if ($pol[0].tiers.opt_in_everywhere // false) then ($pol[0].tiers["opt-in"] // []) else [] end) as $names
         | (.mcpServers + ([$names[] | select($o[0].mcpServers[.] != null) | {key: ., value: $o[0].mcpServers[.]}] | from_entries)) as $want
         | ($sh[0].mcpServers) == $want and (del(.mcpServers) == ($sh[0] | del(.mcpServers)))' \
        "$ROOT/1_cloud-configs/dist/mcp.project.json" >/dev/null; then
        ok "R3 shipped .mcp.json IS the deriver's output + the opt-in tier the policy ships everywhere"
    else
        bad "R3 $SHIPPED differs from 1_cloud-configs/dist/mcp.project.json (+ opt-in tier per mcp-policy.json) — run build.sh dotfiles"
    fi
else
    bad "R3 cannot read the claude config SoT mcp-policy.json (set CLAUDE_SOT_DIR or provide a cloud-u-linux sibling)"
fi
if [ "$ROUTER_ONLY" = yes ]; then
    want=$(jq -r '.router.server' "$POL"); have=$(jq -r '.mcpServers|keys|sort|join(",")' "$SHIPPED")
    [ -n "$want" ] && [ "$want" = "$have" ] && ok "R4 shipped .mcp.json == the single router server ($want, router only)" || bad "R4 shipped .mcp.json servers [$have] != the router server [$want] (mcp-policy.json .router.server)"
elif [ -n "$POL" ] && [ -f "$POL" ]; then
    want=$(jq -r '(.tiers.default + (if (.tiers.opt_in_everywhere // false) then (.tiers["opt-in"] // []) else [] end))|unique|join(",")' "$POL"); have=$(jq -r '.mcpServers|keys|sort|join(",")' "$ROOT/_dotfiles/apps/dist/dotfiles/root/mcp.json")
    [ -n "$want" ] && [ "$want" = "$have" ] && ok "R4 shipped .mcp.json == declared default tier (+ opt-in tier when opt_in_everywhere) ($want)" || bad "R4 shipped .mcp.json servers [$have] != declared tiers [$want] (mcp-policy.json .tiers.default + .tiers.opt-in when opt_in_everywhere)"
else
    bad "R4 cannot read the claude config SoT mcp-policy.json (set CLAUDE_SOT_DIR or provide a cloud-u-linux sibling)"
fi
[ -x "$ROOT/_dotfiles/apps/dist/dotfiles/claude/mcp-auth-headers.sh" ] && ok "R5 the headersHelper ships with the dotfiles" || bad "R5 mcp-auth-headers.sh missing/not executable in dist"

# ── part 3: the real fleet ─────────────────────────────────────────────────
if [ "${GITHUB_ACTIONS:-}" = true ] || [ "${FLEET_LIVE:-}" = 1 ]; then
    if [ "${GITHUB_ACTIONS:-}" = true ]; then
        LIVE="$T/live"; sh "$ROOT/9_others/src/fetch-fleet-public.sh" "$M" "$LIVE" || bad "L0 fetch failed"
        args=""
    else
        LIVE="${CLOUD_GIT_BASE:-$HOME/git}"; args="--require-all"
    fi
    expect L1 0 'fleet dotfiles: [0-9]+ repo' -- sh "$FLEET" --check $args "$ROOT/_dotfiles/apps/src" "$ROOT/_dotfiles/apps/dist/dotfiles" "$LIVE"
else
    echo "SKIP L1 live fleet (set FLEET_LIVE=1, or run in CI)"
fi

echo "dotfiles-fleet: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
