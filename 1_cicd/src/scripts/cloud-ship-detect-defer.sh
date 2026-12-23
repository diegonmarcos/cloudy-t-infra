#!/usr/bin/env bash
# cloud-ship-detect-defer.sh — leave out of this Ship the services whose committed dist/ is not rendered yet (#2236).
# The containers courier names them in client_payload.defer when a render commit (or a dist-only push) sits on top of
# a src push that render-dist has not rendered. The courier renders them and dispatches Ship again for them, so
# building them now would only be refused by the dist drift guard, which stays as it is.
#
#   env: SHIP_CANDIDATES  service dirs detect resolved (space-separated)
#        SHIP_DEFER       service dirs to leave out (space-separated, may be empty)
#   prints: the candidates that stay
set -euo pipefail
keep=""
for d in ${SHIP_CANDIDATES:-}; do
  case " ${SHIP_DEFER:-} " in
    *" $d "*) echo "deferred: $d is not rendered yet; its render dispatches its own Ship" >&2 ;;
    *) keep="${keep:+$keep }$d" ;;
  esac
done
printf '%s' "$keep"
