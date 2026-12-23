#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/cgc-db-token-not-in-url.test.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2241: ensure_repos (cloud-cgc-db-update.sh) clones and refreshes with a token without ever putting it in a URL, in git's
# argv or in .git/config; git gets it from a credential helper. ensure_repos is run for real with a recording git stub.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
UPD="$ROOT/1_cicd/src/ops/cloud-cgc-db-update.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
REAL_GIT="$(command -v git)"
FAKE="FAKE$$token"
FAILS=0
check() { if [ "$2" = 0 ]; then echo "ok:   $1"; else echo "FAIL: $1"; FAILS=$((FAILS + 1)); fi; }

mkdir -p "$T/bin"
cat > "$T/bin/git" <<STUB
#!/bin/sh
echo "\$*" >> "$T/argv"
case " \$* " in
  *" clone "*|*" fetch "*) printf 'protocol=https\nhost=github.com\n\n' | GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0 "$REAL_GIT" credential fill >> "$T/creds" 2>/dev/null ;;
esac
case " \$* " in *" clone "*) for a; do d=\$a; done; mkdir -p "\$d/.git" ;; esac
exit 0
STUB
chmod +x "$T/bin/git"
echo '{"runtime":{"octocode":{"repo_map":{"pub":"pub-repo"}}}}' > "$T/bj.json"

run() { # script
  : > "$T/argv"; : > "$T/creds"; rm -rf "$T/repos"
  sed -n '/^ensure_repos() {/,/^}/p' "$1" > "$T/fn.sh"
  for _pass in clone refresh; do
    env -u GIT_CONFIG_COUNT PATH="$T/bin:$PATH" HOME="$T" REPOS_ROOT="$T/repos" BJ="$T/bj.json" TOKEN="$FAKE" CGC_SCRATCH="$T" \
      bash -c 'restore_mtimes() { :; }; . "$1"; ensure_repos' _ "$T/fn.sh" >> "$T/out" 2>&1
  done
}

run "$UPD"
grep -q ' clone ' "$T/argv" && grep -q ' fetch ' "$T/argv"; check "a clone and a refresh ran" $?
! grep -q "$FAKE" "$T/argv"; check "the token is in no git argument (URL or config)" $?
[ "$(grep -c "^password=$FAKE\$" "$T/creds")" -ge 2 ]; check "clone and fetch get the token from the credential helper" $?

# mutant: the old token URL must be caught
sed 's#url="https://github.com/diegonmarcos/${remote}.git"$#url="https://x-access-token:${TOKEN}@github.com/diegonmarcos/${remote}.git"#' "$UPD" > "$T/mutant.sh"
! cmp -s "$UPD" "$T/mutant.sh"; check "mutation applied" $?
run "$T/mutant.sh"
grep -q "$FAKE" "$T/argv"; check "mutant (token back in the URL) is caught" $?

[ "$FAILS" = 0 ] && echo PASS || { echo FAILED; exit 1; }
