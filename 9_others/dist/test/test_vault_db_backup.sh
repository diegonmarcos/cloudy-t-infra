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
case "$*" in *"borg create"*) [ -n "${FAKE_BORG_FAIL:-}" ] && exit 1; cat > "$FAKE_PAYLOAD";; esac
exit 0
D
chmod +x "$W/docker"
mkvol() { rm -rf "$W/vol"; mkdir -p "$W/vol"; python3 - "$W/vol/db.sqlite3" "$1" "$2" <<'P'
import sqlite3, sys
c = sqlite3.connect(sys.argv[1]); c.execute("create table users(id)"); c.execute("create table ciphers(id)")
for i in range(int(sys.argv[2])): c.execute("insert into users values (?)", (i,))
for i in range(int(sys.argv[3])): c.execute("insert into ciphers values (?)", (i,))
c.commit()
P
}
run() { rm -f "$W/log" "$W/payload"; : > "$W/log"
  env VOLUME="$W/vol" DOCKER="$W/docker" SQLITE3="$W/sqlite3" STATE="$W/state" NO_ALERT=1 FAKE_LOG="$W/log" FAKE_PAYLOAD="$W/payload" "$@" sh "$S" 2>&1; }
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
echo "vault-db-backup: passed $pass, failed $fail"; [ "$fail" -eq 0 ]
