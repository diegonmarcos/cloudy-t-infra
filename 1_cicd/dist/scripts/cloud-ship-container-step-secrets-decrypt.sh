# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/scripts/cloud-ship-container-step-secrets-decrypt.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# Step: Decrypt secrets.yaml via sops -> dist/.secrets + .secrets.d/ + .secrets.json
# Sourced by cloud-ship-container-engine.sh — do not execute directly
#
# Three lossless materialisations of the same decrypted material — every container
# gets all three auto-mounted by _shared/engine.nix when src/secrets.yaml is present:
#   .secrets        env_file (KEY=VALUE)        → $KEY in container env
#   .secrets.d/<KEY> one file per key            → /run/secrets/<KEY>
#   .secrets.json   {"KEY":"value", ...}          → /run/secrets.json
# All written mode 0600 so SSH keys / strict-perm consumers work without entrypoint chmod.
#
# Path: $DIST_DIR/.secrets (NOT $DIST_DIR/compose/.secrets).
# step_compose forces `--project-directory .` (deploy-compose.sh:89), pinning the
# compose project root to the SERVICE directory regardless of v1/v2 layout. With
# that flag, docker-compose resolves the YAML's `env_file: [".secrets"]` relative
# to the project root → /opt/containers/<svc>/.secrets. Putting secrets inside
# compose/ would only work if --project-directory pointed at the compose-file
# directory; it doesn't. Verified 2026-04-27 (ship run 24998852451).

# #2214 declared per-KEY import from another service's secrets (least privilege, no second copy in the
# vault). build.json:
#   "secrets_from": [{"service": "<other service dir>", "keys": {"<SOURCE_KEY>": "<KEY_HERE>", ...}}]
# The source service's sops file is in the checkout already (overlay-private-secrets.sh puts every vault
# file at <svc>/src/secrets.yaml); it is decrypted here, in the job, and ONLY the listed keys are written,
# under their declared names. A missing file or key fails the step. Values never reach a log: only the
# service and key NAMES are logged. Prints the imported object as JSON on stdout.
# #2235 {"shared": "<file>.yaml", "keys": ...} imports from a vault _shared/ sops file (a value with no service of its own);
# overlay-private-secrets.sh puts exactly the declared files at <service>/.imports/.
secrets_import_json() {
    local imports="$1" root out n i svc src keys k as v
    root="$(dirname "$SERVICE_DIR")"
    out='{}'
    n=$(printf '%s' "$imports" | jq 'length')
    i=0
    while [ "$i" -lt "$n" ]; do
        svc=$(printf '%s' "$imports" | jq -r ".[$i].shared // empty")
        if [ -n "$svc" ]; then
            printf '%s' "$svc" | grep -Eq '^[a-z0-9][a-z0-9_-]{1,80}\.yaml$' || { log "FATAL: secrets_from[$i]: invalid shared file name" >&2; return 1; }
            src="$SERVICE_DIR/.imports/$svc"
            [ -f "$src" ] || { log "FATAL: secrets_from $svc: the overlay did not provide the shared file" >&2; return 1; }
        else
            svc=$(printf '%s' "$imports" | jq -r ".[$i].service // empty")
            printf '%s' "$svc" | grep -Eq '^[a-z0-9][a-z0-9_-]{1,80}$' || { log "FATAL: secrets_from[$i]: invalid service name" >&2; return 1; }
            src="$root/$svc/src/secrets.yaml"
            [ -f "$src" ] || { log "FATAL: secrets_from $svc: no secrets.yaml in the checkout" >&2; return 1; }
        fi
        keys=$(printf '%s' "$imports" | jq -c ".[$i].keys // {}")
        [ "$(printf '%s' "$keys" | jq 'type == "object" and length > 0')" = true ] || { log "FATAL: secrets_from $svc: keys must be a non-empty {SOURCE: NAME} object" >&2; return 1; }
        v=$(sops -d --output-type json "$src") || { log "FATAL: secrets_from $svc: decrypt failed" >&2; return 1; }
        for k in $(printf '%s' "$keys" | jq -r 'keys[]'); do
            as=$(printf '%s' "$keys" | jq -r --arg k "$k" '.[$k]')
            printf '%s' "$as" | grep -Eq '^[A-Z][A-Z0-9_]*$' || { log "FATAL: secrets_from $svc: target name for $k is not an env name" >&2; unset v; return 1; }
            case "$k" in _*) log "FATAL: secrets_from $svc: $k is metadata, not a secret" >&2; unset v; return 1;; esac
            printf '%s' "$v" | jq -e --arg k "$k" 'has($k)' >/dev/null || { log "FATAL: secrets_from $svc: key $k is not in its secrets" >&2; unset v; return 1; }
            out=$(jq -n --argjson o "$out" --argjson s "$v" --arg k "$k" --arg as "$as" '$o + {($as): $s[$k]}')
            log "Imported $svc:$k as $as" >&2
        done
        unset v
        i=$((i+1))
    done
    printf '%s' "$out"
}

step_secrets() {
    CURRENT_STEP="secrets"
    secrets_file="$SRC_DIR/secrets.yaml"
    _imports=$(jq -c '.secrets_from // []' "$SERVICE_DIR/build.json" 2>/dev/null || echo '[]')

    if [ ! -f "$secrets_file" ] && [ "$_imports" = "[]" ]; then
        log "No secrets.yaml -- skipping"
        return 0
    fi

    SECRETS_DIR="$DIST_DIR"
    mkdir -p "$SECRETS_DIR"

    log "Decrypting secrets -> dist/.secrets{,.d/,.json}"

    # Decrypt once to JSON — all extraction done by jq, never parse secret values as text
    if [ -f "$secrets_file" ]; then
        _secrets_json=$(sops -d --output-type json "$secrets_file")
    else
        _secrets_json='{}'
    fi
    # #2214 declared per-key imports, merged like a fragment: a name defined twice fails the step.
    if [ "$_imports" != "[]" ]; then
        _imp_json=$(secrets_import_json "$_imports") || { unset _secrets_json _imp_json; return 1; }
        _dup=$(jq -rn --argjson a "$_secrets_json" --argjson b "$_imp_json" \
            '[($b | keys[]) as $k | select($a | has($k)) | $k] | join(" ")')
        if [ -n "$_dup" ]; then
            log "FATAL: secrets_from redefines key(s) already set: $_dup"
            unset _secrets_json _imp_json
            return 1
        fi
        _secrets_json=$(jq -n --argjson a "$_secrets_json" --argjson b "$_imp_json" '$a + $b')
        unset _imp_json _dup
    fi

    # Fragments: src/secrets.<name>.yaml, merged into the same three outputs.
    # Adding a key to secrets.yaml needs its sops data key, i.e. the PRIVATE age
    # key; a NEW file needs only the public recipient in .sops.yaml. Without
    # fragments a value that had to leave plaintext (#760: the backup DAGs' S3
    # key id, public in git) could only move to sops on the one laptop holding
    # the key. A key defined twice fails the step: a silent override would make
    # which value ships depend on glob order. `_`-metadata (each file's own
    # _credentials block, required by secrets-schema.md) is never shipped, so
    # it is neither merged nor compared.
    for _frag in "$SRC_DIR"/secrets.*.yaml; do
        [ -f "$_frag" ] || continue
        _frag_json=$(sops -d --output-type json "$_frag" | jq 'with_entries(select(.key | startswith("_") | not))')
        _dup=$(jq -rn --argjson a "$_secrets_json" --argjson b "$_frag_json" \
            '[($b | keys[]) as $k | select($a | has($k)) | $k] | join(" ")')
        if [ -n "$_dup" ]; then
            log "FATAL: $(basename "$_frag") redefines key(s) already set: $_dup"
            unset _secrets_json _frag_json
            return 1
        fi
        _secrets_json=$(jq -n --argjson a "$_secrets_json" --argjson b "$_frag_json" '$a + $b')
        log "Merged fragment $(basename "$_frag") ($(echo "$_frag_json" | jq 'keys | length') keys)"
    done
    unset _frag_json _dup

    # ── .secrets dotenv (env_file format) ─────────────────────────────
    # Newlines escaped (env_file format can't carry literal \n).
    # Single-quote values containing $ so compose doesn't interpolate them.
    # Top-level keys starting with "_" are metadata (e.g. _credentials) — filtered out.
    echo "$_secrets_json" \
      | jq -r 'to_entries[] | select(.key | startswith("_") | not) |
          .value = (.value | tostring | gsub("\n"; "\\n")) |
          if (.value | test("[$]"))
          then "\(.key)='"'"'\(.value)'"'"'"
          else "\(.key)=\(.value)"
          end' \
      > "$SECRETS_DIR/.secrets"
    chmod 0600 "$SECRETS_DIR/.secrets"

    # ── .secrets.json (single canonical JSON) ──────────────────────────
    # For app-side consumption (Rust serde_json, Node require, jq) without
    # parsing the dotenv form. Same _-prefix filter as .secrets.
    echo "$_secrets_json" \
      | jq 'with_entries(select(.key | startswith("_") | not))' \
      > "$SECRETS_DIR/.secrets.json"
    chmod 0600 "$SECRETS_DIR/.secrets.json"

    # ── .secrets.d/<KEY> (one file per key) ────────────────────────────
    # jq -r preserves multi-line values byte-for-byte (PEM, SSH keys, certs).
    # Default dir 0700 / file 0600 — required for SSH `ssh -i` to accept a key.
    #
    # But .secrets.d/ is bind-mounted read-only into the container at /run/secrets,
    # and a container that runs as a NON-ROOT user (image UID != the deploy user
    # that owns these files) then can't traverse the 0700 dir or read the 0600
    # file — the app silently falls back / fails to load the secret. Such services
    # declare `secrets.container_readable = true` in build.json to get dir 0755 /
    # file 0644 (host is single-tenant; the file is already exposed to exactly the
    # container that would read it). Do NOT set this for services that mount an SSH
    # private key — ssh(1) refuses a group/other-readable key. Data-driven, default
    # stays strict. Fixed 2026-07-15 (g-workspace-mcp SA key unreadable by appuser).
    _cr=$(jq -r '.secrets.container_readable // false' "$SERVICE_DIR/build.json" 2>/dev/null || echo false)
    if [ "$_cr" = "true" ]; then _dmode=0755; _fmode=0644; else _dmode=0700; _fmode=0600; fi
    mkdir -p "$SECRETS_DIR/.secrets.d"
    chmod "$_dmode" "$SECRETS_DIR/.secrets.d"
    # container_readable is declared per SERVICE, but a service holds a MIX of
    # material: a certificate its non-root user must read, and next to it a
    # private key that ssh(1) will refuse outright if it is group- or
    # other-readable. The paragraph above asked the author not to combine the two
    # ("Do NOT set this for services that mount an SSH private key") and nothing
    # enforced it, so one `container_readable = true` was enough to write a
    # private key 0644 on the VM. A comment is not an enforcement.
    #
    # So the mode is decided per KEY, from the material itself: anything carrying
    # a PEM/OpenSSH private-key armour or an age identity stays 0600 whatever
    # build.json asked for, and the relaxation applies only to the rest. grep -q
    # is used deliberately — it answers the question without putting a byte of
    # the value anywhere a log could pick it up.
    #
    # The armour test alone is too coarse, though, and it took out the one case
    # this flag was introduced for. A Google/Firebase service-account credential
    # is a JSON DOCUMENT that carries a PEM in its private_key field, so it
    # matches the armour test and got forced back to 0600 — which is exactly the
    # g-workspace-mcp breakage noted above, reintroduced. What tells a credential
    # DOCUMENT apart from bare key material is that it parses as a JSON object,
    # and no strict-permission consumer accepts one: ssh -i, age and PuTTY all
    # read the armour directly and reject JSON outright, so there is nothing left
    # to protect by keeping it strict. A PEM held as a plain scalar value is
    # written to .secrets.d/ as raw text rather than as an object, so bare key
    # material is unaffected and still stays 0600.
    _strict_keys=""
    for key in $(echo "$_secrets_json" | jq -r 'keys[] | select(startswith("_") | not)'); do
        echo "$_secrets_json" | jq -r --arg k "$key" '.[$k] | tostring' > "$SECRETS_DIR/.secrets.d/$key"
        _kmode=$_fmode
        if [ "$_kmode" != "0600" ] \
           && ! jq -e 'type == "object"' "$SECRETS_DIR/.secrets.d/$key" >/dev/null 2>&1 \
           && grep -qE 'PRIVATE KEY-----|AGE-SECRET-KEY-1|PuTTY-User-Key-File' \
                "$SECRETS_DIR/.secrets.d/$key" 2>/dev/null; then
            _kmode=0600
            _strict_keys="$_strict_keys $key"
        fi
        chmod "$_kmode" "$SECRETS_DIR/.secrets.d/$key"
    done
    unset _secrets_json
    log "Secrets split -> .secrets.d/ ($(ls "$SECRETS_DIR/.secrets.d" | wc -l) files, dir $_dmode / files $_fmode)"
    # Names only, never values: knowing WHICH key was kept strict is what makes a
    # container that cannot read its secret diagnosable without a second ship.
    [ -n "$_strict_keys" ] && log "Kept 0600 despite container_readable (private key material):$_strict_keys"
    unset _strict_keys _kmode

    # Extract JWKS key as PEM file (multi-line value can't go in env_file)
    if [ -n "${JWKS_FILE:-}" ] && [ -f "$SRC_DIR/$JWKS_FILE" ]; then
        JWKS_DEST_PATH="${JWKS_DEST:-config/oidc_jwks.pem}"
        mkdir -p "$DIST_DIR/$(dirname "$JWKS_DEST_PATH")"
        sops -d --extract '["key"]' "$SRC_DIR/$JWKS_FILE" > "$DIST_DIR/$JWKS_DEST_PATH"
        chmod 600 "$DIST_DIR/$JWKS_DEST_PATH"
        log "JWKS key -> $JWKS_DEST_PATH"
    fi

    # Write secrets hash for change detection (engine reads $SERVICE_DIR/.secrets-hash-new)
    sha256sum "$SECRETS_DIR/.secrets" 2>/dev/null | cut -c1-16 > "$SERVICE_DIR/.secrets-hash-new"

    log "Secrets decrypted"
}
