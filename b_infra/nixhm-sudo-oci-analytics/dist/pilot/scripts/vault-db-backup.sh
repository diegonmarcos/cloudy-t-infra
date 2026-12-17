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
#   3. age -r <recipient>  (the borg repo is created WITHOUT borg encryption: the payload is already age ciphertext, so no
#      borg passphrase or key has to exist anywhere)
#   4. docker exec -i borg-server borg create --stdin  -> repo /backup/media/vault-db, archive vaultdb-<UTC time>
#   5. prune (daily/weekly/monthly), write $STATE/last.json (archive, size, time, plaintext sha256), alert on any failure
# The borg server runs on THIS host (oci-apps), next to the vault: the archive survives a corrupted or deleted vault volume,
# not the loss of the host. It talks to borg through `docker exec`, so no ssh key and no secret is involved.
# Env (for tests): VOLUME DOCKER SQLITE3 AGE REPO CONTAINER STATE RECIPIENT NTFY_WG_BASE NTFY_BASE TOPIC NO_ALERT VM NOW
set -eu
VOLUME="${VOLUME:-/var/lib/docker/volumes/vaultwarden_vaultwarden_data/_data}"
DOCKER="${DOCKER:-docker}"; SQLITE3="${SQLITE3:-sqlite3}"; AGE="${AGE:-age}"
CONTAINER="${CONTAINER:-borg-server}"; REPO="${REPO:-/backup/media/vault-db}"
STATE="${STATE:-/var/lib/vault-db-backup}"
RECIPIENT="${RECIPIENT:-age1u575hx8h4t5cgle2uznmyfy75e7cgd02h9t5dax506luz9e05vlqxtd7pq}"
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

[ -f "$VOLUME/db.sqlite3" ] || die "no $VOLUME/db.sqlite3"
$SUDO cp "$VOLUME/db.sqlite3" "$T/" || die "copy of db.sqlite3 failed"
for x in -wal -shm; do [ -f "$VOLUME/db.sqlite3$x" ] && { $SUDO cp "$VOLUME/db.sqlite3$x" "$T/" || die "copy of db.sqlite3$x failed"; }; done
$SUDO chown -R "$(id -u):$(id -g)" "$T"
"$SQLITE3" "$T/db.sqlite3" ".backup '$T/snap.sqlite3'" || die "sqlite3 .backup failed"
[ "$("$SQLITE3" "$T/snap.sqlite3" 'pragma integrity_check;')" = ok ] || die "integrity_check failed on the snapshot"
USERS=$("$SQLITE3" "$T/snap.sqlite3" 'select count(*) from users;'); CIPHERS=$("$SQLITE3" "$T/snap.sqlite3" 'select count(*) from ciphers;')
{ [ "$USERS" -gt 0 ] && [ "$CIPHERS" -gt 0 ]; } || die "snapshot has users=$USERS ciphers=$CIPHERS (refusing to publish an empty vault)"
SHA=$(sha256sum "$T/snap.sqlite3" | cut -d' ' -f1)
"$AGE" -r "$RECIPIENT" -o "$T/db.sqlite3.age" "$T/snap.sqlite3" || die "age encryption failed"
SIZE=$(wc -c < "$T/db.sqlite3.age" | tr -d ' ')
ARCH="vaultdb-$(date -u +%Y-%m-%dT%H%M%SZ)"
"$DOCKER" exec "$CONTAINER" sh -c "[ -d '$REPO' ] || borg init --encryption=none '$REPO'" || die "borg init failed"
"$DOCKER" exec -i "$CONTAINER" borg create --stdin-name db.sqlite3.age --comment "plain-sha256=$SHA users=$USERS ciphers=$CIPHERS" --stats "$REPO::$ARCH" - < "$T/db.sqlite3.age" || die "borg create failed"
"$DOCKER" exec "$CONTAINER" borg prune --keep-daily 14 --keep-weekly 8 --keep-monthly 12 "$REPO" || die "borg prune failed"
printf '{"ok":true,"archive":"%s","repo":"%s","age_bytes":%s,"users":%s,"ciphers":%s,"plain_sha256":"%s","at":"%s"}\n' "$ARCH" "$REPO" "$SIZE" "$USERS" "$CIPHERS" "$SHA" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$STATE/last.json"
echo "vault-db-backup ok: $ARCH ($SIZE bytes age, $CIPHERS ciphers)"
