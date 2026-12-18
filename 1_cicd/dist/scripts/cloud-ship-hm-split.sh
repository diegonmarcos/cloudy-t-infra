#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/scripts/cloud-ship-hm-split.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# Split delivery decision (#2166 A2). Prints "on" or "off" for one VM.
#   on  = the hosted job only BUILDS and EXPORTS the closure (no WireGuard key, no ssh); the oci-apps-ship job imports and activates.
# Usage: cloud-ship-hm-split.sh <vm> [split_input]       env: HM_SPLIT_VMS (space list), HM_SPLIT_DEFAULT (true|false)
set -euo pipefail
vm="${1:?vm}"; inp="${2:-false}"
case " ${HM_SPLIT_VMS:-} " in *" $vm "*) ;; *) echo off; exit 0 ;; esac
if [ "$inp" = true ] || [ "${HM_SPLIT_DEFAULT:-false}" = true ]; then echo on; else echo off; fi
