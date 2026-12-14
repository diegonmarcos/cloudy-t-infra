#!/bin/sh

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/scripts/sops-gen-value.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# Prints ONE random secret value of LENGTH hex characters to stdout (used by sops-create.yml; the caller masks it).
# LENGTH is the size of the consumed string: 64 (default, openssl rand -hex 32, the historic token form) or 16, 24
# or 32. oauth2-proxy (agy, #2066) takes a cookie secret only as a 16-, 24- or 32-byte string, so its COOKIE_SECRET
# is length 32 (openssl rand -hex 16 = 32 characters = 32 bytes); a 64-character value stops it from starting.
# Anything else is refused, and the output length is checked, so a short or failed generation never reaches sops.
set -eu
LEN="${1:-64}"
case "$LEN" in 16|24|32|64) ;; *) echo "sops-gen-value: length must be 16, 24, 32 or 64 (got '$LEN')" >&2; exit 2 ;; esac
VAL="$(openssl rand -hex $((LEN / 2)))"
case "$VAL" in *[!0-9a-f]*) echo "sops-gen-value: generation failed" >&2; exit 1 ;; esac
[ "${#VAL}" -eq "$LEN" ] || { echo "sops-gen-value: generation failed" >&2; exit 1; }
printf '%s' "$VAL"
