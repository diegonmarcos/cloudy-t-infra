#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_vault_db_backup.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2166 step 5: vault-db-backup.sh (vm-pilot) against a fake docker/borg and a real SQLite + age.
# Proves: a good snapshot is encrypted (age) and handed to `borg create --stdin` in repo vault-db with a plaintext-sha comment;
# the borg repo is created unencrypted only when missing; last.json is written; an empty vault, a corrupt DB, a failed borg
# create and a failed age encryption each refuse to publish, write ok:false and alert at priority 5; no plaintext reaches borg.
set -u
ROOT="$(cd "$(dirname "$0")" && pwd)"
while [ ! -d "$ROOT/b_infra/_shared/vm-pilot" ] && [ "$ROOT" != "/" ]; do ROOT="$(dirname "$ROOT")"; done
S="$ROOT/b_infra/_shared/vm-pilot/src/modules/scripts/vault-db-backup.sh"
# CI's ubuntu runner has no age: install it (passwordless sudo there); anywhere else the test needs it already
if ! command -v age >/dev/null; then (sudo -n apt-get install -y -qq age >/dev/null 2>&1 || apt-get install -y -qq age >/dev/null 2>&1) || true; fi
command -v age >/dev/null && command -v age-keygen >/dev/null && command -v python3 >/dev/null || { echo "needs age (+age-keygen) and python3"; exit 1; }
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
pass=0; fail=0
ck() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "  ok   $1"; else fail=$((fail+1)); echo "  FAIL $1 (want '$3', got '$2')"; fi; }
# sqlite3 CLI shim over python's sqlite3: ".backup 'file'" and single statements
cat > "$W/sqlite3" <<'P'
#!/usr/bin/env python3
import sqlite3, sys, re
db, cmd = sys.argv[1], sys.argv[2]
c = sqlite3.connect(db)
m = re.match(r"\.backup '(.*)'", cmd)
if m:
    d = sqlite3.connect(m.group(1)); c.backup(d); d.close(); sys.exit(0)
for r in c.execute(cmd.rstrip(';')): print(r[0])
P
chmod +x "$W/sqlite3"
cat > "$W/docker" <<'D'
#!/bin/sh
echo "$*" >> "$FAKE_LOG"
case "$*" in
  *"borg create"*) [ -n "${FAKE_BORG_FAIL:-}" ] && exit 1; cat > "$FAKE_PAYLOAD";;
  *"borg extract"*) if [ -n "${FAKE_EXTRACT_MUTATE:-}" ]; then { cat "$FAKE_PAYLOAD"; printf x; }; else cat "$FAKE_PAYLOAD"; fi;;
  *"borg list"*) cat "$FAKE_LIST" 2>/dev/null;;
  *"df -Pk"*) printf 'Filesystem 1024-blocks Used Available Capacity Mounted\nfake 1 1 %s 1%% /\n' "${FAKE_BORG_FREE_KB-100000000}";;
esac
exit 0
D
chmod +x "$W/docker"
# age shim: FAKE_AGE_MUTATE flips a byte of the ciphertext it writes; age-keygen shim: FAKE_LEAK copies the identity next to itself
cat > "$W/age" <<'A'
#!/bin/sh
real=$(PATH="$REAL_PATH" command -v age); "$real" "$@" || exit $?
if [ -n "${FAKE_AGE_MUTATE:-}" ]; then
  for a in "$@"; do :; done; out=""; prev=""; for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
  case " $* " in *" -d "*) ;; *) [ -n "$out" ] && printf 'Z' | dd of="$out" bs=1 seek=200 conv=notrunc 2>/dev/null;; esac
fi
A
cat > "$W/age-keygen" <<'A'
#!/bin/sh
real=$(PATH="$REAL_PATH" command -v age-keygen); "$real" "$@" || exit $?
if [ -n "${FAKE_LEAK:-}" ]; then prev=""; for a in "$@"; do [ "$prev" = "-o" ] && cp "$a" "$(dirname "$a")/leaked.txt"; prev="$a"; done; fi
A
chmod +x "$W/docker" "$W/age" "$W/age-keygen"
export REAL_PATH="$PATH"
mkvol() { rm -rf "$W/vol"; mkdir -p "$W/vol"; python3 - "$W/vol/db.sqlite3" "$1" "$2" <<'P'
import sqlite3, sys
c = sqlite3.connect(sys.argv[1]); c.execute("create table users(id)"); c.execute("create table ciphers(id)")
for i in range(int(sys.argv[2])): c.execute("insert into users values (?)", (i,))
for i in range(int(sys.argv[3])): c.execute("insert into ciphers values (?)", (i,))
c.commit()
P
}
run() { rm -f "$W/log" "$W/payload"; : > "$W/log"
  env VAULT_BACKUP_TEST=1 AGE="$W/age" AGE_KEYGEN="$W/age-keygen" VOLUME="$W/vol" DOCKER="$W/docker" SQLITE3="$W/sqlite3" STATE="$W/state" NO_ALERT=1 FAKE_LOG="$W/log" FAKE_PAYLOAD="$W/payload" "$@" sh "$S" 2>&1; }
# real age identity for the round trip
age-keygen -o "$W/id.txt" >/dev/null 2>&1; REC=$(age-keygen -y "$W/id.txt")

mkvol 2 5
o=$(run RECIPIENT="$REC"); rc=$?
ck "good snapshot: ok line" "$(printf '%s' "$o" | grep -c '^vault-db-backup ok: vaultdb-')" 1
ck "borg repo init is unencrypted and only when missing" "$(grep -c "borg init --encryption=none" "$W/log")" 1
ck "borg create --stdin into repo vault-db with the plaintext sha comment" "$(grep -c "borg create --stdin-name db.sqlite3.age --comment plain-sha256=.* users=2 ciphers=5 --stats /backup/media/vault-db::vaultdb-" "$W/log")" 1
ck "the payload handed to borg is age ciphertext, not SQLite" "$(head -c 21 "$W/payload")" "age-encryption.org/v1"
age -d -i "$W/id.txt" -o "$W/plain.sqlite3" "$W/payload" 2>/dev/null
ck "the payload decrypts to a database with the 5 ciphers" "$(python3 -c "import sqlite3;print(sqlite3.connect('$W/plain.sqlite3').execute('select count(*) from ciphers').fetchone()[0])")" 5
ck "last.json records ok, archive, size and sha" "$(python3 -c "import json;d=json.load(open('$W/state/last.json'));print(d['ok'],d['archive'].startswith('vaultdb-'),d['age_bytes']>0,len(d['plain_sha256']))")" "True True True 64"
ck "prune policy applied" "$(grep -c 'borg prune --keep-daily 14 --keep-weekly 8 --keep-monthly 12' "$W/log")" 1

mkvol 0 0; o=$(run RECIPIENT="$REC")
ck "empty vault refused" "$(printf '%s' "$o" | grep -c '^vault-db-backup FAILED: .*refusing to publish an empty vault')" 1
ck "empty vault: nothing sent to borg" "$(grep -c 'borg create' "$W/log")" 0
ck "empty vault: alert at priority 5 path (ALERT line) and ok:false" "$(printf '%s' "$o" | grep -c '^ALERT Vault DB backup FAILED')$(grep -c '"ok":false' "$W/state/last.json")" 11
mkvol 1 1; echo "garbage" > "$W/vol/db.sqlite3"; o=$(run RECIPIENT="$REC")
ck "corrupt DB refused" "$(printf '%s' "$o" | grep -c '^vault-db-backup FAILED')" 1
mkvol 1 1; o=$(run RECIPIENT="$REC" FAKE_BORG_FAIL=1)
ck "failed borg create fails the run and alerts" "$(printf '%s' "$o" | grep -c '^vault-db-backup FAILED: borg create failed')$(printf '%s' "$o" | grep -c '^ALERT')" 11
mkvol 1 1; o=$(run RECIPIENT="not-an-age-key")
ck "failed encryption refuses and sends nothing to borg" "$(printf '%s' "$o" | grep -c '^vault-db-backup FAILED: age encryption failed')$(grep -c 'borg create' "$W/log")" 10
ck "alert is priority 5" "$(grep -c 'alert 5 "Vault DB backup FAILED"' "$S")" 1

# --- #2201 full disk: a loud failure before anything is written ---
mkvol 2 5; o=$(run RECIPIENT="$REC" FAKE_BORG_FREE_KB=100)
ck "D borg filesystem too full: fails loudly, alert sent, no borg create" "$(printf '%s' "$o" | grep -c '^vault-db-backup FAILED: not enough free space on the borg-repository filesystem')$(printf '%s' "$o" | grep -c '^ALERT Vault DB backup FAILED')$(grep -c 'borg create' "$W/log")" 110
ck "D a full disk leaves last.json ok:false" "$(grep -c '"ok":false' "$W/state/last.json")" 1
mkvol 2 5; o=$(run RECIPIENT="$REC" FAKE_LOCAL_FREE_KB=10)
ck "D working filesystem too full: fails before any copy, nothing sent to borg" "$(printf '%s' "$o" | grep -c '^vault-db-backup FAILED: not enough free space on the working-copy filesystem')$(grep -c 'borg create' "$W/log")" 10
mkvol 2 5; o=$(run RECIPIENT="$REC" FAKE_BORG_FREE_KB=)
ck "D unreadable free space refuses to write blind" "$(printf '%s' "$o" | grep -c '^vault-db-backup FAILED: cannot read the free space')" 1
mkvol 2 5; o=$(run RECIPIENT="$REC")
ck "D enough space: the run still succeeds" "$(printf '%s' "$o" | grep -c '^vault-db-backup ok: vaultdb-')" 1

# --- #2166 C: ephemeral-identity verification, read-back from borg, recipient source of truth ---
mkvol 2 5; o=$(run RECIPIENT="$REC")
ck "C ciphertext has TWO recipients (owner + ephemeral): the header lists two X25519 stanzas" "$(head -c 400 "$W/payload" | grep -ac '^-> X25519')" 2
ck "C ephemeral identity decrypt-back is required: last.json records age_sha256 and the verification kind" "$(python3 -c "import json;d=json.load(open('$W/state/last.json'));print(len(d['age_sha256']),d['verified'])")" "64 decrypt+borg-extract"
ck "C the borg archive comment carries age-sha256 equal to last.json" "$(grep -o 'age-sha256=[0-9a-f]*' "$W/log" | head -1 | cut -d= -f2)" "$(python3 -c "import json;print(json.load(open('$W/state/last.json'))['age_sha256'])")"
ck "C borg extract --stdout read-back ran" "$(grep -c 'borg extract --stdout' "$W/log")" 1
mkvol 2 5; o=$(run RECIPIENT="$REC" FAKE_AGE_MUTATE=1)
ck "C mutated ciphertext: refused, never reaches borg" "$(printf '%s' "$o" | grep -c '^vault-db-backup FAILED: ciphertext does not decrypt')$(grep -c 'borg create' "$W/log")" 10
mkvol 2 5; o=$(run RECIPIENT="")
ck "C missing owner recipient: refused" "$(printf '%s' "$o" | grep -c '^vault-db-backup FAILED: no owner age recipient')$(grep -c 'borg create' "$W/log")" 10
mkvol 2 5; o=$(run RECIPIENT="$REC" FAKE_LEAK=1)
ck "C ephemeral identity left on disk: refused" "$(printf '%s' "$o" | grep -c '^vault-db-backup FAILED: an age identity is still on disk')" 1
mkvol 2 5; o=$(run RECIPIENT="$REC" FAKE_EXTRACT_MUTATE=1)
ck "C archive that reads back differently from what was encrypted: fails the run" "$(printf '%s' "$o" | grep -c '^vault-db-backup FAILED: borg extract sha256 differs')" 1
ck "C the temp dir (identity included) is gone after a run" "$(ls -d "${TMPDIR:-/tmp}"/tmp.* 2>/dev/null | while read d; do [ "$d" = "$W" ] || grep -l AGE-SECRET-KEY "$d"/* 2>/dev/null; done | wc -l | tr -d ' ')" 0
# without VAULT_BACKUP_TEST an environment RECIPIENT is ignored: the owner recipient constant is used
mkvol 2 5; rm -f "$W/payload"; : > "$W/log"
o=$(env AGE="$W/age" AGE_KEYGEN="$W/age-keygen" VOLUME="$W/vol" DOCKER="$W/docker" SQLITE3="$W/sqlite3" STATE="$W/state" NO_ALERT=1 FAKE_LOG="$W/log" FAKE_PAYLOAD="$W/payload" RECIPIENT="$REC" sh "$S" 2>&1)
ck "C a stray RECIPIENT is ignored outside the harness (owner key, so the test identity cannot decrypt)" "$(age -d -i "$W/id.txt" "$W/payload" >/dev/null 2>&1 && echo decrypts || echo owner-only)" owner-only
# source of truth: the owner recipient in the script equals .sops.yaml &diego; a differing copy is caught
SOT=$(sed -n 's/.*&diego \(age1[a-z0-9]*\).*/\1/p' "$ROOT/.sops.yaml" | head -1)
INS=$(sed -n 's/^OWNER_RECIPIENT="\(age1[a-z0-9]*\)"$/\1/p' "$S")
ck "C OWNER_RECIPIENT equals the source of truth (.sops.yaml &diego)" "$INS" "$SOT"
sed 's/^OWNER_RECIPIENT="age1/OWNER_RECIPIENT="age1x/' "$S" > "$W/mut.sh"
INS2=$(sed -n 's/^OWNER_RECIPIENT="\(age1[a-z0-9]*\)"$/\1/p' "$W/mut.sh")
ck "C mutation: a recipient that differs from the source of truth is caught" "$([ "$INS2" != "$SOT" ] && echo caught)" caught
# --- weekly verify ---
V="$ROOT/b_infra/_shared/vm-pilot/src/modules/scripts/vault-db-verify.sh"
printf 'age-encryption.org/v1\npayload-a' > "$W/payload"; SA=$(sha256sum "$W/payload" | cut -d' ' -f1)
printf 'vaultdb-2026-12-10T031700Z|plain-sha256=aa age-sha256=%s users=1 ciphers=1\nvaultdb-2026-12-17T031700Z|plain-sha256=aa age-sha256=%s users=1 ciphers=1\n' "$SA" "$SA" > "$W/list"
vrun() { env DOCKER="$W/docker" STATE="$W/vstate" NO_ALERT=1 FAKE_LOG="$W/log" FAKE_PAYLOAD="$W/payload" FAKE_LIST="$W/list" "$@" sh "$V" 2>&1; }
o=$(vrun); ck "C weekly verify: newest + one older archive both ok" "$(printf '%s' "$o" | grep -c '^vault-db-verify ok: OK .* OK ')" 1
o=$(vrun FAKE_EXTRACT_MUTATE=1); ck "C weekly verify: a rotted archive alerts" "$(printf '%s' "$o" | grep -c '^ALERT Vault DB backup verify FAILED')" 1
# #2178: an archive without the age-sha256 comment is LEGACY: reported, never a pass, never picked, never a failure by itself
printf 'vaultdb-2026-12-09T031700Z|plain-sha256=aa users=1 ciphers=1\nvaultdb-2026-12-10T031700Z|plain-sha256=aa age-sha256=%s users=1 ciphers=1\nvaultdb-2026-12-17T031700Z|plain-sha256=aa age-sha256=%s users=1 ciphers=1\n' "$SA" "$SA" > "$W/list"
for _i in 1 2 3 4 5 6; do o=$(vrun); case "$o" in *"vault-db-verify ok: OK vaultdb-2026-12-17T031700Z OK vaultdb-2026-12-10T031700Z"*"legacy"*"vaultdb-2026-12-09T031700Z"*) _lg=$((${_lg:-0}+1)) ;; esac; done
ck "C weekly verify: a legacy archive (no age-sha256) is never picked, always reported as legacy (6/6 runs)" "${_lg:-0}" 6
printf 'vaultdb-2026-12-10T031700Z|plain-sha256=aa age-sha256=%s users=1 ciphers=1\nvaultdb-2026-12-17T031700Z|plain-sha256=aa users=1 ciphers=1\n' "$SA" > "$W/list"
o=$(vrun); ck "C weekly verify: the newest archive without the comment FAILS (writer broken)" "$(printf '%s' "$o" | grep -c '^ALERT Vault DB backup verify FAILED: the newest archive')" 1
printf 'vaultdb-2026-12-09T031700Z|plain-sha256=aa users=1 ciphers=1\n' > "$W/list"
o=$(vrun); ck "C weekly verify: only legacy archives FAILS (nothing verifiable)" "$(printf '%s' "$o" | grep -c '^ALERT Vault DB backup verify FAILED: no archive')" 1
printf 'vaultdb-2026-12-10T031700Z|plain-sha256=aa age-sha256=%s users=1 ciphers=1\nvaultdb-2026-12-17T031700Z|plain-sha256=aa age-sha256=%s users=1 ciphers=1\n' "$SA" "$SA" > "$W/list"
ck "C weekly verify: ops_backups topic and priority 5 and a weekly timer" "$(grep -c 'TOPIC:-ops_backups' "$V")$(grep -c 'alert 5' "$V")$(grep -c 'OnCalendar=Sun' "$ROOT/b_infra/_shared/vm-pilot/src/modules/agents/vault-backup.nix")" 111
# --- borg prompt guard (2026-12-18 03:17 run died on "previously unknown unencrypted repository") ---
for f in "$S" "$V"; do n=$(basename "$f"); ck "C $n: every borg docker exec carries BORG_UNKNOWN_UNENCRYPTED_REPO_ACCESS_IS_OK=yes" "$(grep -c '"\$DOCKER" exec' "$f")" "$(grep -c '"\$DOCKER" exec \$BORGENV' "$f")"; ck "C $n: BORGENV sets the answer" "$(grep -c '^BORGENV=.*BORG_UNKNOWN_UNENCRYPTED_REPO_ACCESS_IS_OK=yes' "$f")" 1; done
sed 's/ \$BORGENV//' "$V" > "$W/mutv.sh"
ck "C mutation: dropping BORGENV from a borg call is caught" "$([ "$(grep -c '"\$DOCKER" exec' "$W/mutv.sh")" != "$(grep -c '"\$DOCKER" exec \$BORGENV' "$W/mutv.sh")" ] && echo caught)" caught
echo "vault-db-backup: passed $pass, failed $fail"; [ "$fail" -eq 0 ]
