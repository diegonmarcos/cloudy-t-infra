#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_step_secrets_import.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# Tester for the declared per-KEY secret import (#2214) in cloud-ship-container-step-secrets-decrypt.sh.
#
# Contract: build.json `secrets_from: [{service, keys: {SOURCE: NAME}}]` writes ONLY the listed keys of the
# other service's sops file into this service's three outputs, under their declared names; an unlisted key
# (the admin one) never arrives; a missing key or file fails the step and writes nothing; no value is logged.
# Sources the REAL step with a stub `sops` that prints the fixture as JSON (no age key needed).
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
STEP="$ROOT/1_cicd/src/scripts/cloud-ship-container-step-secrets-decrypt.sh"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
PASSES=0; FAILS=0
ok()  { PASSES=$((PASSES+1)); echo "  ok   $1"; }
bad() { FAILS=$((FAILS+1));  echo "  FAIL $1"; }

mkdir -p "$TMP/bin"
cat > "$TMP/bin/sops" <<'SOPS'
#!/bin/sh
for a; do f="$a"; done; cat "$f"
SOPS
chmod +x "$TMP/bin/sops"

run_step() {
    PATH="$TMP/bin:$PATH" SRC_DIR="$1/src" DIST_DIR="$1/dist" SERVICE_DIR="$1" \
        bash -c 'log() { echo "[step] $*"; }; . "$0"; step_secrets' "$STEP" > "$1/out" 2>&1
}

# A source service holding the sorter's credential next to an admin key.
mkcase() { # <name> <build.json>
    local d="$TMP/$1/repo"; mkdir -p "$d/target/src" "$d/stalwart/src"
    echo '{"ME_PASSWORD":"s3cr3t-me","ADMIN_PASSWORD":"s3cr3t-admin","_credentials":{"me":{"password":"s3cr3t-me"}}}' > "$d/stalwart/src/secrets.yaml"
    echo "$2" > "$d/target/build.json"
    echo "$d/target"
}

# 1: only the listed key arrives, renamed; no own secrets.yaml needed
C=$(mkcase one '{"secrets_from":[{"service":"stalwart","keys":{"ME_PASSWORD":"JMAP_PASSWORD"}}]}')
if run_step "$C"; then ok "import: step exits 0 without an own secrets.yaml"; else bad "import: step failed"; sed 's/^/    /' "$C/out"; fi
[ "$(cat "$C/dist/.secrets" 2>/dev/null)" = 'JMAP_PASSWORD=s3cr3t-me' ] && ok "import: .secrets holds exactly the listed key, renamed" || bad "import: .secrets wrong"
[ "$(jq -c . "$C/dist/.secrets.json" 2>/dev/null)" = '{"JMAP_PASSWORD":"s3cr3t-me"}' ] && ok "import: .secrets.json holds exactly the listed key" || bad "import: .secrets.json wrong"
[ "$(ls "$C/dist/.secrets.d" 2>/dev/null | tr '\n' ' ')" = 'JMAP_PASSWORD ' ] && ok "import: .secrets.d has only the listed key" || bad "import: .secrets.d wrong"
! grep -rq 's3cr3t-admin\|ADMIN_PASSWORD' "$C/dist" && ok "import: the unlisted admin key never arrives" || bad "import: the admin key leaked into dist"
! grep -q 's3cr3t' "$C/out" && ok "import: no value is logged" || bad "import: a value reached the log"
grep -q 'Imported stalwart:ME_PASSWORD as JMAP_PASSWORD' "$C/out" && ok "import: the key NAMES are logged" || bad "import: no import line"

# 2: a missing key fails red and writes nothing
C=$(mkcase two '{"secrets_from":[{"service":"stalwart","keys":{"SORTER_PASSWORD":"JMAP_PASSWORD"}}]}')
if run_step "$C"; then bad "missing key: step exited 0"; else ok "missing key: step fails"; fi
grep -q 'key SORTER_PASSWORD is not in its secrets' "$C/out" && ok "missing key: named" || bad "missing key: not named"
[ ! -e "$C/dist/.secrets" ] && ok "missing key: no .secrets written" || bad "missing key: .secrets written anyway"

# 3: a missing source file fails red
C=$(mkcase three '{"secrets_from":[{"service":"nope","keys":{"ME_PASSWORD":"JMAP_PASSWORD"}}]}')
if run_step "$C"; then bad "missing file: step exited 0"; else ok "missing file: step fails"; fi

# 4: metadata keys cannot be imported, names must be env names
C=$(mkcase four '{"secrets_from":[{"service":"stalwart","keys":{"_credentials":"CREDS"}}]}')
if run_step "$C"; then bad "metadata: step exited 0"; else ok "metadata: _credentials refused"; fi
C=$(mkcase five '{"secrets_from":[{"service":"stalwart","keys":{"ME_PASSWORD":"jmap-pw"}}]}')
if run_step "$C"; then bad "name: step exited 0"; else ok "name: a non-env target name refused"; fi

# 5: an import may not redefine an own key
C=$(mkcase six '{"secrets_from":[{"service":"stalwart","keys":{"ME_PASSWORD":"A"}}]}')
echo '{"A":"own"}' > "$C/src/secrets.yaml"
if run_step "$C"; then bad "dup: step exited 0"; else ok "dup: an import redefining an own key fails"; fi

# 6: no secrets_from and no secrets.yaml: unchanged skip
C=$(mkcase seven '{}')
run_step "$C" && grep -q 'No secrets.yaml -- skipping' "$C/out" && [ ! -e "$C/dist/.secrets" ] && ok "none: unchanged skip" || bad "none: behaviour changed"

# 7 (#2235): a declared _shared/ file, brought by the overlay only for the declaring service
V="$TMP/vault/Linux-Containers/_shared"; mkdir -p "$V"
printf '{"RESTIC_PASSWORD":"s3cr3t-repo","BORG_PASSPHRASE":"s3cr3t-borg","sops":{}}\n' > "$V/legacy.yaml"
printf 'sops:\n' >> "$V/legacy.yaml"
C=$(mkcase eight '{"secrets_from":[{"shared":"legacy.yaml","keys":{"RESTIC_PASSWORD":"RUSTIC_PASSWORD"}}]}')
OVERLAY_MIN=0 sh "$ROOT/1_cicd/src/ops/overlay-private-secrets.sh" "$TMP/vault" "$(dirname "$C")" > "$TMP/overlay.out" 2>&1
[ -f "$C/.imports/legacy.yaml" ] && [ ! -e "$(dirname "$C")/stalwart/.imports" ] && [ ! -e "$(dirname "$C")/_shared" ] \
    && ok "shared: the overlay provides the file to the declaring service only" || { bad "shared: overlay wrong"; sed 's/^/    /' "$TMP/overlay.out"; }
sed -i '$d' "$C/.imports/legacy.yaml"   # the stub sops prints the file: keep the JSON part
run_step "$C" && [ "$(cat "$C/dist/.secrets")" = 'RUSTIC_PASSWORD=s3cr3t-repo' ] && ! grep -rq 's3cr3t-borg' "$C/dist" \
    && ok "shared: only the listed key arrives, renamed" || { bad "shared: import wrong"; sed 's/^/    /' "$C/out"; }
! grep -q 's3cr3t' "$C/out" "$TMP/overlay.out" && ok "shared: no value is logged" || bad "shared: a value reached the log"
C=$(mkcase nine '{"secrets_from":[{"shared":"../x.yaml","keys":{"A":"B"}}]}')
if run_step "$C"; then bad "shared: a path accepted"; else ok "shared: a path as file name is refused"; fi

echo "test_step_secrets_import: $PASSES passed, $FAILS failed"
[ "$FAILS" -eq 0 ]
