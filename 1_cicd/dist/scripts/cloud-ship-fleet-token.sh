# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/scripts/cloud-ship-fleet-token.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# cloud-ship-fleet-token.sh — sourced by cloud-ship-lib.sh and cloud-ship-container-engine.sh. No shebang.
# #2491 the one GitHub credential, on stdout for a pipe (never an argument): the job's GH_TOKEN_REPO, else the
# declared vault entry decrypted with the fleet age key. Empty and non-zero when neither is available.
fleet_token() {
    if [ -n "${GH_TOKEN_REPO:-}" ]; then printf '%s' "$GH_TOKEN_REPO"; return 0; fi
    _ft_src="${HOME}/git/cloud-vault/Linux-Containers/infra-obs_dagu/src/secrets.yaml"
    [ -f "$_ft_src" ] && command -v sops >/dev/null 2>&1 || return 1
    sops -d --extract '["GITHUB_TOKEN"]' "$_ft_src" 2>/dev/null
}
