#!/bin/sh

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : cloudy-t-infra/b_infra/nixhm-sudo-oci-analytics/src/pilot/scripts/vault-db-backup.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-nix-homemanager-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# vault-db-backup (#2166 step 5): nightly consistent snapshot of the Vaultwarden SQLite DB, age-encrypted (same recipient as
# the old CI job), pushed into the fleet's borg server. Replaces the CI workflow vault-db-backup.yml and its WireGuard peer
# (vault-backup, 10.0.0.202).
#   1. copy db.sqlite3 (+ -wal, -shm) out of the vaultwarden data volume, `sqlite3 .backup` replays the WAL
#   2. refuse to publish unless integrity_check is ok and users>0 and ciphers>0
#   3. age -r <owner recipient> -r <ephemeral recipient>  (the borg repo is created WITHOUT borg encryption: the payload is
#      already age ciphertext, so no borg passphrase or key has to exist anywhere). The ephemeral identity is generated in the
#      job temp dir, used ONCE to decrypt the ciphertext straight back (sha256 must equal the plaintext's, integrity_check
#      must be ok), then deleted; the trap removes the whole temp dir. Nothing the owner holds is needed to prove the backup
#      decrypts, and a backup that does not decrypt is never published.
#   4. docker exec -i borg-server borg create --stdin  -> repo /backup/media/vault-db, archive vaultdb-<UTC time>, comment
#      carries plain-sha256 and age-sha256; then `borg extract --stdout` the archive back and require the same age-sha256
#   5. prune (daily/weekly/monthly), write $STATE/last.json (archive, size, time, plaintext sha256, age_sha256), alert on any
#      failure. vault-db-verify.sh (weekly timer) re-verifies the newest archive and one random older one.
# The borg server runs on THIS host (oci-apps), next to the vault: the archive survives a corrupted or deleted vault volume,
# not the loss of the host. It talks to borg through `docker exec`, so no ssh key and no secret is involved.
# Env (for tests): VOLUME DOCKER SQLITE3 AGE AGE_KEYGEN REPO CONTAINER STATE RECIPIENT (the RECIPIENT override is honoured ONLY with VAULT_BACKUP_TEST=1) NTFY_WG_BASE NTFY_BASE TOPIC NO_ALERT VM NOW
set -eu
VOLUME="${VOLUME:-/var/lib/docker/volumes/vaultwarden_vaultwarden_data/_data}"
BORGENV="-e BORG_UNKNOWN_UNENCRYPTED_REPO_ACCESS_IS_OK=yes -e BORG_RELOCATED_REPO_ACCESS_IS_OK=yes"  # #2166: a recreated borg-server container has no cache, borg would prompt and abort (2026-12-18 03:17 run)
DOCKER="${DOCKER:-docker}"; SQLITE3="${SQLITE3:-sqlite3}"; AGE="${AGE:-age}"; AGE_KEYGEN="${AGE_KEYGEN:-age-keygen}"
CONTAINER="${CONTAINER:-borg-server}"; REPO="${REPO:-/backup/media/vault-db}"
STATE="${STATE:-/var/lib/vault-db-backup}"
# OWNER_RECIPIENT is the owner's age public key, a copy of .sops.yaml &diego (test_vault_db_backup.sh fails when they differ).
# An environment override is refused outside the test harness: a stray RECIPIENT must never redirect the backup.
OWNER_RECIPIENT="age1u575hx8h4t5cgle2uznmyfy75e7cgd02h9t5dax506luz9e05vlqxtd7pq"
if [ -n "${VAULT_BACKUP_TEST:-}" ]; then RECIPIENT="${RECIPIENT-$OWNER_RECIPIENT}"; else RECIPIENT="$OWNER_RECIPIENT"; fi
NTFY_WG_BASE="${NTFY_WG_BASE:-http://10.0.0.6:8090}"; NTFY_BASE="${NTFY_BASE:-https://rss.diegonmarcos.com}"
TOPIC="${TOPIC:-ops_backups}"; VM="${VM:-oci-apps}"
SUDO=""; [ "$(id -u)" -ne 0 ] && SUDO=sudo
mkdir -p "$STATE"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT

alert() { # alert <priority> <title> <body>
  if [ -n "${NO_ALERT:-}" ]; then echo "ALERT $2: $3"; return 0; fi
  for _b in "$NTFY_WG_BASE" "$NTFY_BASE"; do
    curl -sf --max-time 5 -X POST "$_b/$TOPIC" -H "Title: [$VM] $2" -H "Priority: $1" -H "Tags: floppy_disk,vault" -d "$3" >/dev/null 2>&1 && return 0
  done; return 1
}
die() { echo "vault-db-backup FAILED: $1" >&2
  printf '{"ok":false,"error":"%s","at":"%s"}\n' "$1" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$STATE/last.json"
  alert 5 "Vault DB backup FAILED" "$1. Until it succeeds the only copies of the vault DB are the live instance and the GHCR snapshots up to the last CI run."
  exit 1; }

# #2201 free-space pre-checks: a full disk must fail LOUDLY here (alert to ops_backups, last.json ok:false), never leave a half-written archive
# or a truncated working copy. local: the temp copies (db + snapshot + decrypted copy + ciphertext, about 4x the db) ; borg: the new archive plus
# the repository's segment and prune headroom (2x the ciphertext + 64 MB) on the borg server's filesystem.
free_kb_local() { if [ -n "${VAULT_BACKUP_TEST:-}" ] && [ -n "${FAKE_LOCAL_FREE_KB:-}" ]; then echo "$FAKE_LOCAL_FREE_KB"; else df -Pk "$T" | awk 'NR==2{print $4}'; fi; }
free_kb_borg() { "$DOCKER" exec $BORGENV "$CONTAINER" df -Pk "$(dirname "$REPO")" 2>/dev/null | awk 'NR==2{print $4}'; }
need_free() { # need_free <what> <free_kb> <need_kb>
  case "$2" in ''|*[!0-9]*) die "cannot read the free space of the $1 filesystem (got '$2'): refusing to write blind";; esac
  [ "$2" -ge "$3" ] || die "not enough free space on the $1 filesystem: $2 KB free, $3 KB needed (disk full: no archive was written)"
}

[ -f "$VOLUME/db.sqlite3" ] || die "no $VOLUME/db.sqlite3"
DBKB=$(( ( $(wc -c < "$VOLUME/db.sqlite3") + 1023 ) / 1024 ))
need_free working-copy "$(free_kb_local)" $(( DBKB * 4 + 51200 ))
$SUDO cp "$VOLUME/db.sqlite3" "$T/" || die "copy of db.sqlite3 failed"
for x in -wal -shm; do [ -f "$VOLUME/db.sqlite3$x" ] && { $SUDO cp "$VOLUME/db.sqlite3$x" "$T/" || die "copy of db.sqlite3$x failed"; }; done
$SUDO chown -R "$(id -u):$(id -g)" "$T"
"$SQLITE3" "$T/db.sqlite3" ".backup '$T/snap.sqlite3'" || die "sqlite3 .backup failed"
[ "$("$SQLITE3" "$T/snap.sqlite3" 'pragma integrity_check;')" = ok ] || die "integrity_check failed on the snapshot"
USERS=$("$SQLITE3" "$T/snap.sqlite3" 'select count(*) from users;'); CIPHERS=$("$SQLITE3" "$T/snap.sqlite3" 'select count(*) from ciphers;')
{ [ "$USERS" -gt 0 ] && [ "$CIPHERS" -gt 0 ]; } || die "snapshot has users=$USERS ciphers=$CIPHERS (refusing to publish an empty vault)"
SHA=$(sha256sum "$T/snap.sqlite3" | cut -d' ' -f1)
[ -n "$RECIPIENT" ] || die "no owner age recipient (the backup would not be decryptable by the owner)"
umask 077
"$AGE_KEYGEN" -o "$T/eph.key" >/dev/null 2>&1 || die "ephemeral age identity could not be generated"
EPH=$("$AGE_KEYGEN" -y "$T/eph.key" 2>/dev/null) || die "ephemeral age recipient could not be derived"
[ -n "$EPH" ] && [ "$EPH" != "$RECIPIENT" ] || die "ephemeral recipient is empty or equals the owner recipient"
"$AGE" -r "$RECIPIENT" -r "$EPH" -o "$T/db.sqlite3.age" "$T/snap.sqlite3" || die "age encryption failed"
# decrypt right back with the ephemeral identity: same bytes, readable database
"$AGE" -d -i "$T/eph.key" -o "$T/verify.sqlite3" "$T/db.sqlite3.age" || die "ciphertext does not decrypt with the ephemeral identity"
[ "$(sha256sum "$T/verify.sqlite3" | cut -d' ' -f1)" = "$SHA" ] || die "decrypted sha256 differs from plain_sha256"
[ "$("$SQLITE3" "$T/verify.sqlite3" 'pragma integrity_check;')" = ok ] || die "integrity_check failed on the decrypted copy"
rm -f "$T/eph.key" "$T/verify.sqlite3"
if grep -rl "AGE-SECRET-KEY" "$T" >/dev/null 2>&1; then die "an age identity is still on disk after verification"; fi
SIZE=$(wc -c < "$T/db.sqlite3.age" | tr -d ' ')
AGE_SHA=$(sha256sum "$T/db.sqlite3.age" | cut -d' ' -f1)
ARCH="vaultdb-$(date -u +%Y-%m-%dT%H%M%SZ)"
need_free borg-repository "$(free_kb_borg)" $(( ( SIZE + 1023 ) / 1024 * 2 + 65536 ))
"$DOCKER" exec $BORGENV "$CONTAINER" sh -c "[ -d '$REPO' ] || borg init --encryption=none '$REPO'" || die "borg init failed"
"$DOCKER" exec $BORGENV -i "$CONTAINER" borg create --stdin-name db.sqlite3.age --comment "plain-sha256=$SHA age-sha256=$AGE_SHA users=$USERS ciphers=$CIPHERS" --stats "$REPO::$ARCH" - < "$T/db.sqlite3.age" || die "borg create failed"
# read the archive back out of borg: the stored bytes must be the bytes we encrypted and verified
BACK=$("$DOCKER" exec $BORGENV "$CONTAINER" borg extract --stdout "$REPO::$ARCH" db.sqlite3.age | sha256sum | cut -d' ' -f1) || die "borg extract failed"
[ "$BACK" = "$AGE_SHA" ] || die "borg extract sha256 differs from age_sha256 (archive $ARCH is not what was encrypted)"
"$DOCKER" exec $BORGENV "$CONTAINER" borg prune --keep-daily 14 --keep-weekly 8 --keep-monthly 12 "$REPO" || die "borg prune failed"
printf '{"ok":true,"archive":"%s","repo":"%s","age_bytes":%s,"users":%s,"ciphers":%s,"plain_sha256":"%s","age_sha256":"%s","verified":"decrypt+borg-extract","at":"%s"}\n' "$ARCH" "$REPO" "$SIZE" "$USERS" "$CIPHERS" "$SHA" "$AGE_SHA" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$STATE/last.json"
echo "vault-db-backup ok: $ARCH ($SIZE bytes age, $CIPHERS ciphers)"
