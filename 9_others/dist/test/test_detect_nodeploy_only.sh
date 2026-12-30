#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_detect_nodeploy_only.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# Tester for cloud-ship-detect-nodeploy-only.sh + 1_cicd/src/ship-no-deploy-paths.json.
# A containers-push whose every path is declared no-deploy is a proven no-op
# (green); anything else must stay verdict=empty (red) so a detection miss
# cannot pass as success. #760: a push of only fleet plumbing went red.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
S="$ROOT/1_cicd/src/scripts/cloud-ship-detect-nodeploy-only.sh"
P=0; F=0
t() { local want="$1" name="$2"; shift 2; if printf '%s\n' "$@" | (cd "$FX" && bash "$S2" 2>/dev/null); then got=0; else got=1; fi
      [ "$got" = "$want" ] && { P=$((P+1)); echo "  ok   $name"; } || { F=$((F+1)); echo "  FAIL $name (exit $got, want $want)"; }; }
# ── _shared/ files nothing consumes are a proven no-op (run 50037246283) ──────
# The resolver that picks the services to ship says "no consumer (ships nothing)" for a data/helper
# file no service names. A dispatch made only of such files is then a no-op, not a detection miss.
# Fixture: a throwaway repo with the scripts + the no-deploy list and a minimal a_solutions.
FX=$(mktemp -d); trap 'rm -rf "$FX"' EXIT
mkdir -p "$FX/1_cicd/src/scripts" "$FX/a_solutions/_shared" "$FX/a_solutions/svc_a/src"
cp "$ROOT/1_cicd/src/ship-no-deploy-paths.json" "$FX/1_cicd/src/"
cp "$S" "$ROOT/1_cicd/src/scripts/cloud-ship-detect-engine-consumers.sh" "$FX/1_cicd/src/scripts/"
echo '{ x = 1; }' > "$FX/a_solutions/_shared/engine.nix"
echo '{}' > "$FX/a_solutions/_shared/orphan.json"
echo '{}' > "$FX/a_solutions/_shared/read-by-svc.json"
echo 'echo hi' > "$FX/a_solutions/_shared/orphan.sh"
echo '{}' > "$FX/a_solutions/svc_a/build.json"
echo '{ d = ../../_shared/read-by-svc.json; }' > "$FX/a_solutions/svc_a/src/flake.nix"
(cd "$FX" && git init -q . && git add -A && git -c user.email=t@t -c user.name=t commit -qm fx)
S2="$FX/1_cicd/src/scripts/cloud-ship-detect-nodeploy-only.sh"
t2() { local want="$1" name="$2"; shift 2; if printf '%s\n' "$@" | (cd "$FX" && bash "$S2" 2>/dev/null); then got=0; else got=1; fi
       [ "$got" = "$want" ] && { P=$((P+1)); echo "  ok   $name"; } || { F=$((F+1)); echo "  FAIL $name (exit $got, want $want)"; }; }
t 0 "_dispatch only"                      _dispatch/prep.sh
t 0 "archived files only (run 51756070065)" z_archive/bc-obs_lgtm/src/templates/datasources.yml.tpl z_archive/z_backup_all/x.md
t 1 "archive plus a service path is NOT"   z_archive/x.md infra-obs_dagu/src/dags/x.yaml
t 1 "a _z_archive-like sibling with src/ is NOT" z_archive-new/src/a
t 0 "fleet plumbing only (#760 push)"     .githooks/history-gate .github/workflows/leak-scan.yml .gitleaks.toml _dispatch/prep.sh
t 1 "a service path is NOT a no-op"       .githooks/pre-push infra-obs_dagu/src/dags/x.yaml
t 0 "a root file is in no service"          .gitleaks.toml config.json
t 0 "a non-service dir is in no service"     xgithub/workflows/a.yml
t 0 "another root file is in no service"    .gitleaks.toml.bak
t 1 "nothing changed is not a proven no-op"

t2 0 "unconsumed _shared data + helper only"       _shared/orphan.json _shared/orphan.sh
t2 0 "unconsumed _shared plus plumbing"            _shared/orphan.json .github/workflows/x.yml
t2 0 "CI-only _shared test file ships nothing"     _shared/test-something.mjs
t2 1 "a _shared file a service reads is NOT a no-op" _shared/read-by-svc.json
t2 1 "mixed: orphan + consumed is NOT a no-op"     _shared/orphan.json _shared/read-by-svc.json
t2 1 "the engine fans out, NOT a no-op"            _shared/engine.nix
t2 1 "orphan _shared + a service path is NOT"      _shared/orphan.json svc_a/src/flake.nix

# ── Outside every service = nothing to ship; inside one with nothing resolved = missed (red) ──
MIRROR=".claude/skills/c3-infra/SKILL.md _dotfiles/apps/src/claude/x.md _dotfiles/apps/dist/x.md"
t2 0 "claude mirrors only (run 52708656058)"       $MIRROR
t2 1 "mirrors plus a service src is NOT"           $MIRROR svc_a/src/flake.nix
t2 1 "any file in a service dir is NOT"            svc_a/README.md
t2 1 "a deleted service's build.json is NOT"       svc_gone/build.json
mutant() {  # $1 = sed script breaking the rule, $2 = want from the REAL script, rest = paths
  local edit="$1" want="$2" got; shift 2
  sed "$edit" "$S" > "$FX/1_cicd/src/scripts/mutant.sh"
  ! cmp -s "$S" "$FX/1_cicd/src/scripts/mutant.sh" || { F=$((F+1)); echo "  FAIL mutant did not apply: $edit"; return; }
  if printf '%s\n' "$@" | (cd "$FX" && bash 1_cicd/src/scripts/mutant.sh 2>/dev/null); then got=0; else got=1; fi
  [ "$got" != "$want" ] && { P=$((P+1)); echo "  ok   mutant caught: $edit"; } || { F=$((F+1)); echo "  FAIL mutant survived: $edit"; }
}
mutant 's/^\[ -d a_solutions\/_shared \] || exit 1$/exit 1/' 0 $MIRROR
mutant '/^printf .*build\\\.json.*&& exit 1$/d;s/&& exit 1$/\&\& true/' 1 svc_a/src/flake.nix

mv "$FX/a_solutions" "$FX/a_solutions.off"
t2 1 "a_solutions absent: cannot prove, NOT a no-op" _shared/orphan.json
mv "$FX/a_solutions.off" "$FX/a_solutions"
echo "test_detect_nodeploy_only: $P passed, $F failed"
[ "$F" -eq 0 ]
