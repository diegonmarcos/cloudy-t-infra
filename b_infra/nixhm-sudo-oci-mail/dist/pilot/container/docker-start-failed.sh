#!/bin/sh

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : src/modules/container/docker-start-failed.sh
# ║   Engine : b_infra/_shared/vm-pilot/build.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# OnFailure of docker.service (#2340): systemd gave up after its bounded retries.
# ONE error alert, carrying the cause from dockerd's own log.
NTFY_BASE="${NTFY_BASE:-https://rss.diegonmarcos.com}"
NTFY_WG_BASE="${NTFY_WG_BASE:-http://10.0.0.6:8090}"
TOPIC="health_containers"
VM="${VM:-$(hostname -s 2>/dev/null || echo unknown)}"

cause=$(journalctl -u docker.service -n 80 -o cat --no-pager 2>/dev/null \
  | grep -iE '^failed |level=(error|fatal)|start request repeated|result' | grep -v 'broken pipe' \
  | tail -n 3 | cut -c1-200)
body="source=docker-start-failed severity=error host=$VM service=docker | docker.service did not start and systemd stopped retrying. Cause: ${cause:-not found in the journal}"
logger -p daemon.err -t docker-start-failed "$body" 2>/dev/null || true
for base in "$NTFY_WG_BASE" "$NTFY_BASE"; do
  curl -sf --max-time 5 -X POST "$base/$TOPIC" \
    -H "Title: [$VM] docker.service did not start" \
    -H "Priority: 4" \
    -H "Tags: docker,$VM" \
    -d "$body" >/dev/null 2>&1 && exit 0
done
logger -p daemon.warn -t docker-start-failed "ntfy unreachable" 2>/dev/null || true
exit 0
