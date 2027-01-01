#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/vault-secrets-path.test.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2517 the vault's Shared/ is becoming Secrets/. Every CI reader that names a vault Shared/ path must handle both names
# until the files have moved and the old one is dropped: a file with such a line and no "Secrets" anywhere is RED.
# config.json is not listed: it only declares the key paths, which the two wireguard scripts rewrite at run time.
set -u
ROOT="${1:-$(cd "$(dirname "$0")/../.." && pwd)}"
bad=0; n=0
while IFS= read -r f; do
  grep -avE '^[[:space:]]*(#|//|\*)|description:|_doc|_source' "$f" | grep -qE 'Shared/(Keys|Providers|configs|others|secrets-mirror)|S[A-Z_]*=Shared|"Shared"' || continue
  n=$((n+1))
  grep -aqE 'Secrets/|=Secrets|"Secrets"' "$f" || { echo "FAIL ${f#"$ROOT"/}: reads the vault under Shared/ only"; bad=$((bad+1)); }
done < <(find "$ROOT/1_cicd/src" "$ROOT/1_cloud-configs/src" -type f \( -name '*.sh' -o -name '*.yml' -o -name '*.js' -o -name '*.ts' -o -name '*.py' \) -not -path '*/node_modules/*')
[ "$n" -ge 10 ] || { echo "FAIL only $n readers found: the scan is not looking at the readers"; bad=$((bad+1)); }
[ "$bad" = 0 ] && echo "vault-secrets-path.test: $n readers handle both" || exit 1
