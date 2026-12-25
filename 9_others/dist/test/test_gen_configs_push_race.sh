#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_gen_configs_push_race.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# test_gen_configs_push_race.sh — the gen-configs dist commit reaches main even
# when main moved during the run (run 51730178112); a real conflict stays red.
set -uo pipefail
ROOT="${GITHUB_WORKSPACE:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
SRC="$ROOT/1_cicd/src/scripts/cloud-ship-gen-configs-push.sh"
FAIL=0; PASS=0
ck() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "  ok   $1"; else FAIL=$((FAIL+1)); echo "  FAIL $1 (want '$3', got '$2')"; fi; }
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
g() { git -c user.name=t -c user.email=t@t "$@"; }

suite() {  # $1 = script under test
  local d="$TMP/$RANDOM$RANDOM" rc
  git init -q --bare -b main "$d/origin.git"
  g clone -q "$d/origin.git" "$d/seed" 2>/dev/null
  ( cd "$d/seed" && for i in 1 2 3; do echo $i > f; echo base > dist; g add f dist; g commit -qm c$i; done && g push -q origin HEAD:main )
  g clone -q --depth 1 "file://$d/origin.git" "$d/run" 2>/dev/null
  ( cd "$d/run" && echo regenerated > dist && g commit -qam "regen [skip ci]" )
  ( cd "$d/seed" && echo other > other && g add other && g commit -qm moved && g push -q origin HEAD:main )
  ( cd "$d/run" && bash "$1" "merge" ) >/dev/null 2>&1; rc=$?
  ck "main moved: push succeeds" "$rc" "0"
  ck "main has the regenerated dist" "$(git -C "$d/origin.git" show main:dist)" "regenerated"
  ck "main keeps the other commit" "$(git -C "$d/origin.git" show main:other 2>/dev/null)" "other"
  ck "the merge does not start other workflows" "$(git -C "$d/origin.git" log -1 --format=%s main)" "merge [skip ci]"

  g clone -q --depth 1 "file://$d/origin.git" "$d/run2" 2>/dev/null
  ( cd "$d/run2" && echo mine > dist && g commit -qam "regen" )
  ( cd "$d/seed" && g pull -q origin main && echo theirs > dist && g commit -qam theirs && g push -q origin HEAD:main )
  ( cd "$d/run2" && bash "$1" "merge" ) >/dev/null 2>&1; rc=$?
  ck "conflicting dist: fails" "$([ "$rc" -ne 0 ] && echo red)" "red"
  ck "conflicting dist: main untouched" "$(git -C "$d/origin.git" show main:dist)" "theirs"
}

suite "$SRC"
for wf in "$ROOT/1_cicd/src/cicd/ship-gen-configs.yml" "$ROOT/.github/workflows/ship-gen-configs.yml"; do
  ck "$(basename "$(dirname "$wf")"): the commit step pushes through the script" "$(grep -c 'bash 1_cicd/src/scripts/cloud-ship-gen-configs-push.sh' "$wf")" "1"
done

M1="$TMP/m1.sh"; sed 's/^TRIES=.*/TRIES=1/' "$SRC" > "$M1"                                    # no retry
M2="$TMP/m2.sh"; sed 's/merge -q --no-edit -m/merge -q -X ours --no-edit -m/' "$SRC" > "$M2"   # picks a side
M3="$TMP/m3.sh"; sed 's/-m "\$MSG \[skip ci\]"/-m "$MSG"/' "$SRC" > "$M3"                      # loses [skip ci]
for m in "$M1" "$M2" "$M3"; do
  if cmp -s "$m" "$SRC"; then FAIL=$((FAIL+1)); echo "  FAIL mutant $(basename "$m") did not apply"; continue; fi
  f0=$FAIL; p0=$PASS; suite "$m" >/dev/null 2>&1; f1=$FAIL; FAIL=$f0; PASS=$p0
  if [ "$f1" -gt "$f0" ]; then PASS=$((PASS+1)); echo "  ok   mutant $(basename "$m") killed"
  else FAIL=$((FAIL+1)); echo "  FAIL mutant $(basename "$m") SURVIVED"; fi
done
echo "── $PASS passed, $FAIL failed ──"
[ "$FAIL" -eq 0 ] && echo PASS || { echo FAILED; exit 1; }
