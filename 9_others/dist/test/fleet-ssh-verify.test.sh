#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/fleet-ssh-verify.test.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2220 fleet-ssh-verify.sh against local bare repos, with an `ssh` stub on PATH that greets and serves them (no network, no
# GitHub, a throwaway key). Also: the workflow stays workflow_dispatch only until the machine user exists.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
S="$ROOT/1_cicd/src/scripts/fleet-ssh-verify.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null; unset GIT_CONFIG_COUNT   # a url.insteadOf would bypass the ssh stub
export FLEET_SIGNAL_SHM="$T/shm" SERVE="$T/remotes"; mkdir -p "$FLEET_SIGNAL_SHM" "$T/bin"
bad=0
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; bad=$((bad+1)); sed 's/^/  | /' "$T/log"; fi; }

cat > "$T/bin/ssh" <<'SH'
#!/usr/bin/env bash
cmd="${!#}"
case " $* " in *" -T "*) echo "Hi $GREET! You've successfully authenticated, but GitHub does not provide shell access." >&2; exit 1 ;; esac
verb="${cmd%% *}"; repo="${cmd#* \'}"; repo="${repo%.git\'}"
case " ${HIDE:-} " in *" $repo "*) echo "ERROR: Repository not found." >&2; exit 1 ;; esac
case " ${RDONLY:-} " in *" $repo "*) [ "$verb" = git-receive-pack ] && { echo "ERROR: Permission denied." >&2; exit 1; } ;; esac
exec "$verb" "$SERVE/$repo.git"
SH
chmod +x "$T/bin/ssh"
for r in o/a o/b o/vault; do
  git init -q --bare -b main "$SERVE/$r.git"
  git init -q -b main "$T/seed" && git -C "$T/seed" -c user.name=t -c user.email=t@t commit -q --allow-empty -m seed
  git -C "$T/seed" push -q "$SERVE/$r.git" main; rm -rf "$T/seed"
done
ssh-keygen -q -t ed25519 -N '' -f "$T/key"; ssh-keygen -q -t ed25519 -N '' -f "$T/other"
echo '{"fleet_identity":{"login":"bot"},"fleet_repos":["o/a","o/b"],"fleet_excluded":[{"repo":"o/vault"}]}' > "$T/d.json"
pub() { printf '{"keys":[{"secret":"FLEET_SSH_KEY","fingerprint_sha256":"%s"}]}' "$(ssh-keygen -l -E sha256 -f "$T/$1.pub" | awk '{print $2}')" > "$T/p.json"; }
pub key
refs() { for r in o/a o/b o/vault; do git -C "$SERVE/$r.git" for-each-ref; done; }
before="$(refs)"
run() {  # env overrides as arguments; the key is given without its trailing newline, as the secrets sync delivers it
  env PATH="$T/bin:$PATH" FLEET_SSH_KEY="$(cat "$T/key")" GREET=bot HIDE=o/vault RDONLY= "$@" bash "$S" "$T/d.json" "$T/p.json" > "$T/log" 2>&1
}
run; rc=$?
chk "green: declared login, both repos writable, vault refused" '[ $rc = 0 ] && grep -q "2 fleet repo(s), 0 failure" "$T/log"'
chk "green: no ref created, no key file left, no private material printed" \
  '[ "$(refs)" = "$before" ] && [ -z "$(ls -A "$FLEET_SIGNAL_SHM")" ] && ! grep -qF -- "$(sed -n 4p "$T/key")" "$T/log"'
run GREET=someone; rc=$?; chk "red: another account" '[ $rc != 0 ] && grep -q "not to the declared machine user" "$T/log"'
run GREET=o; rc=$?;       chk "red: the owner account key" '[ $rc != 0 ] && grep -q "not to a machine user" "$T/log"'
run RDONLY=o/b; rc=$?;    chk "red: a fleet repo without write" '[ $rc != 0 ] && grep -q "cannot push to o/b" "$T/log"'
run "HIDE=o/vault o/a"; rc=$?; chk "red: a fleet repo without access" '[ $rc != 0 ] && grep -q "cannot read o/a" "$T/log"'
run HIDE=; rc=$?;         chk "red: the vault is reachable" '[ $rc != 0 ] && grep -q "excluded from the fleet but" "$T/log"'
pub other; run; rc=$?;    chk "red: fingerprint mismatch" '[ $rc != 0 ] && grep -q "fingerprint" "$T/log"'; pub key
run FLEET_SSH_KEY=; rc=$?; chk "red: no key" '[ $rc != 0 ] && grep -q "FLEET_SSH_KEY is not set" "$T/log"'

for w in 1_cicd/src/cicd/fleet-ssh-verify.yml .github/workflows/fleet-ssh-verify.yml; do
  chk "$w: workflow_dispatch is the only trigger" \
    '[ "$(awk "/^on:/{f=1;next} f&&/^[^ #]/{exit} f&&/^  [^ #]/" "$ROOT/$w")" = "  workflow_dispatch: {}" ]'
done
bash "$ROOT/1_cicd/src/scripts/fleet-signal.sh" lint "$ROOT/.github/workflows" > "$T/log" 2>&1; rc=$?
chk "lint: the fleet-key lints stay clean" '[ $rc = 0 ]'
[ "$bad" -eq 0 ] && echo "fleet-ssh-verify.test: all green" || { echo "fleet-ssh-verify.test: $bad FAILED"; exit 1; }
