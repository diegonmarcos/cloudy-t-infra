#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/ops/test-vault-rotate-secret.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2370 fixture test: a throwaway age key, a throwaway vault and a planted leaked value. Needs sops, age, git.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
age-keygen -o "$T/key" 2>/dev/null; R="$(age-keygen -y "$T/key")"; export SOPS_AGE_KEY_FILE="$T/key"
PLANT="planted-$(openssl rand -hex 8)"
# the public history: a value in a z_archive note, then redacted
git init -q "$T/pub"; cd "$T/pub"; git config user.email t@t; git config user.name t
mkdir -p z_archive; printf 'password: %s\n' "$PLANT" > z_archive/note.md; git add z_archive; git commit -qm leak
printf 'password: ${OLD_PASSWORD}\n' > z_archive/note.md; git commit -qam redact; RED="$(git rev-parse HEAD)"
# the vault: the same value under two services, and a copy inside a longer string
git init -q "$T/v"; cd "$T/v"
for s in a b; do
  mkdir -p "Linux-Containers/$s/src"
  printf 'PASS: %s\nOTHER: keep-this-value\n' "$PLANT" > "Linux-Containers/$s/src/secrets.yaml"
  sops --encrypt --age "$R" --in-place "Linux-Containers/$s/src/secrets.yaml"
done
git add -A .
export VAULT_DIR="$T/v" CHANGED_FILE="$T/changed"
python3 "$HERE/vault-rotate-secret.py" sweep "$R" "$T/report.age" "$T/pub@$RED" > "$T/sweep.log"
grep -q 'matches: 2 ' "$T/sweep.log" || fail "the sweep did not find the planted value twice: $(cat "$T/sweep.log")"
grep -q "$PLANT" "$T/sweep.log" && fail "the sweep log carries the value"
age -d -i "$T/key" "$T/report.age" | grep -q 'Linux-Containers/b/src/secrets.yaml' || fail "report lacks the consumer"
python3 "$HERE/vault-rotate-secret.py" rotate '[{"targets":["Linux-Containers/a/src/secrets.yaml#PASS"],"scope":"#PASS$"}]' > "$T/rotate.log"
[ "$(wc -l < "$T/changed")" = 2 ] || fail "the copy in the second service was not rotated"
A="$(sops -d --extract '["PASS"]' Linux-Containers/a/src/secrets.yaml)"
B="$(sops -d --extract '["PASS"]' Linux-Containers/b/src/secrets.yaml)"
[ "$A" = "$B" ] && [ "$A" != "$PLANT" ] && [ "${#A}" = 32 ] || fail "new value wrong"
[ "$(sops -d --extract '["OTHER"]' Linux-Containers/a/src/secrets.yaml)" = keep-this-value ] || fail "another key changed"
grep -v '^::add-mask::' "$T/rotate.log" | grep -qF "$A" && fail "the rotate log carries the new value"
python3 "$HERE/vault-rotate-secret.py" sweep "$R" "$T/report2.age" "$T/pub@$RED" | grep -q 'matches: 0 ' \
  || fail "the planted value is still in the vault after rotation"
# #2491 copy: the target takes the source's value, other keys stay, the value is not logged, a second run changes nothing
SPEC='[{"source":"Linux-Containers/a/src/secrets.yaml#PASS","targets":["Linux-Containers/b/src/secrets.yaml#OTHER"]}]'
python3 "$HERE/vault-rotate-secret.py" copy "$SPEC" > "$T/copy.log"
[ "$(sops -d --extract '["OTHER"]' Linux-Containers/b/src/secrets.yaml)" = "$A" ] || fail "copy did not set the target"
[ "$(sops -d --extract '["PASS"]' Linux-Containers/b/src/secrets.yaml)" = "$B" ] || fail "copy changed another key"
grep -v '^::add-mask::' "$T/copy.log" | grep -qF "$A" && fail "the copy log carries the value"
[ "$(cat "$T/changed")" = Linux-Containers/b/src/secrets.yaml ] || fail "copy changed list wrong"
python3 "$HERE/vault-rotate-secret.py" copy "$SPEC" | grep -q '^unchanged ' || fail "copy is not idempotent"
[ -s "$T/changed" ] && fail "an unchanged copy was reported as changed"
echo "vault-rotate-secret: all checks passed"
