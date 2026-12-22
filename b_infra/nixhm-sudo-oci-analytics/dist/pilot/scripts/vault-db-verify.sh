#!/bin/sh

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : cloudy-t-infra/b_infra/nixhm-sudo-oci-analytics/src/pilot/scripts/vault-db-verify.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-nix-homemanager-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# vault-db-verify (#2166 A/C): weekly re-verification of the vault DB backups in the borg server. Takes the newest archive and
# ONE random older one, reads each back with `borg extract --stdout` and requires (a) the sha256 recorded in the archive
# comment (age-sha256=...) and (b) an age header. The owner's private key is not on this host, so decryption was proven at
# backup time with the ephemeral identity (vault-db-backup.sh); this timer proves the stored bytes did not rot since.
# Any finding alerts on ops_backups at priority 5 and writes $STATE/verify.json (ok:false).
# Env (for tests): DOCKER CONTAINER REPO STATE NTFY_WG_BASE NTFY_BASE TOPIC NO_ALERT VM PICK_OLDER
set -u
BORGENV="-e BORG_UNKNOWN_UNENCRYPTED_REPO_ACCESS_IS_OK=yes -e BORG_RELOCATED_REPO_ACCESS_IS_OK=yes"  # #2166: a recreated borg-server container has no cache, borg would prompt and abort (2026-12-18 03:17 run)
DOCKER="${DOCKER:-docker}"; CONTAINER="${CONTAINER:-borg-server}"; REPO="${REPO:-/backup/media/vault-db}"
STATE="${STATE:-/var/lib/vault-db-backup}"
NTFY_WG_BASE="${NTFY_WG_BASE:-http://10.0.0.6:8090}"; NTFY_BASE="${NTFY_BASE:-https://rss.diegonmarcos.com}"
TOPIC="${TOPIC:-ops_backups}"; VM="${VM:-oci-apps}"
mkdir -p "$STATE"
alert() {
  if [ -n "${NO_ALERT:-}" ]; then echo "ALERT $2: $3"; return 0; fi
  for _b in "$NTFY_WG_BASE" "$NTFY_BASE"; do
    curl -sf --max-time 5 -X POST "$_b/$TOPIC" -H "Title: [$VM] $2" -H "Priority: $1" -H "Tags: floppy_disk,vault" -d "$3" >/dev/null 2>&1 && return 0
  done; return 1
}
fail() { echo "vault-db-verify FAILED: $1" >&2
  printf '{"ok":false,"error":"%s","at":"%s"}\n' "$1" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$STATE/verify.json"
  alert 5 "Vault DB backup verify FAILED" "$1"; exit 1; }
LIST=$("$DOCKER" exec $BORGENV "$CONTAINER" borg list --format '{archive}|{comment}{NL}' --sort-by timestamp "$REPO" 2>/dev/null) || fail "borg list failed"
[ -n "$LIST" ] || fail "no archives in $REPO"
# #2178: archives written before the age-sha256 comment existed (e.g. vaultdb-2026-12-17T103614Z) carry no checksum to compare, so
# they can neither pass nor fail this check: they are reported as LEGACY (never as a pass), and the newest archive and the random older
# one are picked among the archives that DO carry it. The newest archive overall must carry it, else the backup writer is broken.
VERIFIABLE=$(printf '%s\n' "$LIST" | grep -E '\|(.* )?age-sha256=' || true)
LEGACY=$(printf '%s\n' "$LIST" | grep -vE '\|(.* )?age-sha256=' | cut -d'|' -f1 || true)
[ -n "$VERIFIABLE" ] || fail "no archive in $REPO carries an age-sha256 comment"
NEWEST_ALL=$(printf '%s\n' "$LIST" | tail -n 1 | cut -d'|' -f1)
printf '%s\n' "$VERIFIABLE" | tail -n 1 | grep -q "^$NEWEST_ALL|" || fail "the newest archive $NEWEST_ALL carries no age-sha256 comment (the backup writer dropped it)"
N=$(printf '%s\n' "$VERIFIABLE" | wc -l | tr -d ' ')
NEWEST=$(printf '%s\n' "$VERIFIABLE" | tail -n 1)
PICKS="$NEWEST"
if [ "$N" -gt 1 ]; then
  OLDER=$(printf '%s\n' "$VERIFIABLE" | head -n $((N-1)))
  if [ -n "${PICK_OLDER:-}" ]; then P=$(printf '%s\n' "$OLDER" | grep "^$PICK_OLDER|" | head -n 1)
  else P=$(printf '%s\n' "$OLDER" | shuf -n 1); fi
  [ -n "$P" ] && PICKS="$PICKS
$P"
fi
CHECKED=""
printf '%s\n' "$PICKS" | while IFS='|' read -r A C; do
  want=$(printf '%s' "$C" | tr ' ' '\n' | sed -n 's/^age-sha256=//p' | head -n 1)
  [ -n "$want" ] || { echo "NOWANT $A"; continue; }
  tmp=$(mktemp); trap 'rm -f "$tmp"' EXIT
  "$DOCKER" exec $BORGENV "$CONTAINER" borg extract --stdout "$REPO::$A" db.sqlite3.age > "$tmp" 2>/dev/null
  got=$(sha256sum "$tmp" | cut -d' ' -f1); hdr=$(head -c 21 "$tmp")
  rm -f "$tmp"
  if [ "$got" != "$want" ]; then echo "BAD $A sha"; elif [ "$hdr" != "age-encryption.org/v1" ]; then echo "BAD $A header"; else echo "OK $A"; fi
done > "$STATE/.verify.out"
if grep -q '^BAD\|^NOWANT' "$STATE/.verify.out"; then fail "archive check failed: $(tr '\n' ';' < "$STATE/.verify.out")"; fi
CHK=$(tr '\n' ' ' < "$STATE/.verify.out")
LEG=$(printf '%s' "$LEGACY" | tr '\n' ' ')
[ -z "$LEG" ] || CHK="${CHK}(legacy, no checksum, not verified: $LEG)"
printf '{"ok":true,"checked":"%s","archives":%s,"at":"%s"}\n' "$CHK" "$N" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$STATE/verify.json"
echo "vault-db-verify ok: $CHK"
