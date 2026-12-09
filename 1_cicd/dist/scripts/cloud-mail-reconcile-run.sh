#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/ops/cloud-mail-reconcile-run.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# ── Dispatchable trigger for the declared mail repair: the health_mail-reconcile Dagu DAG (#2057) ──
#
# Gmail is the durable primary. Mail that reached Gmail but not maddy/Stalwart (a Worker leg or an
# edge outage, e.g. the 2026-12-06 hub caddy stall) is repaired by the health_mail-reconcile DAG
# on oci-apps (cloud-u-containers infra-obs_dagu/src/dags/health_mail-reconcile.yaml): it diffs
# Gmail against maddy and Stalwart by Message-ID, re-fetches the missing raw MIME from Gmail and
# re-injects it into maddy over SMTP (maddy dual-writes to Stalwart), capped by MAX_REPAIR and
# idempotent (presence is re-checked first; an ambiguous send is never retried in-run). It runs
# every 3 h. This script lets CI run it on demand, over the mesh, the way Health Mail Full runs.
#
# MODE=status  read-only: the DAG's current status and the tail of its latest run's step logs
#              (how many messages it found missing, and whether it repaired them).
# MODE=run     start the DAG now (same declared steps, same cap), then print the same report.
#              MAX_REPAIR_RUN=N raises the cap for this one run only (after a known, fixed outage).
#
# Nothing here reads or prints a secret; the DAG uses the credentials it already has on oci-apps.
set -euo pipefail
MODE="${MODE:-status}"
DAG="health_mail-reconcile"
SSH_OPTS="${SSH_OPTS:--o BatchMode=yes -o ConnectTimeout=20}"

case "$MODE" in
  status|run) ;;
  *) echo "::error::MODE must be status or run, got '$MODE'"; exit 2 ;;
esac
# #2057: optional one-run cap override (the DAG's MAX_REPAIR_RUN param); integer only.
MAX_REPAIR_RUN="${MAX_REPAIR_RUN:-}"
case "$MAX_REPAIR_RUN" in
  '') START_ARGS="" ;;
  *[!0-9]*) echo "::error::max_repair must be a whole number, got '$MAX_REPAIR_RUN'"; exit 2 ;;
  *) START_ARGS=" -- MAX_REPAIR_RUN=$MAX_REPAIR_RUN"; echo "repair cap for this run: $MAX_REPAIR_RUN" ;;
esac

report() {
  # shellcheck disable=SC2086
  ssh $SSH_OPTS oci-apps bash -s -- "$DAG" <<'EOF'
set -u
dag="$1"
echo "── dagu status $dag ──"
docker exec dagu dagu status "$dag" 2>&1 | tail -20 || echo "(status unavailable)"
echo "── latest run, step logs (tail) ──"
# Dagu keeps run logs under the dagu user's XDG data dir (seen 2026-12-06:
# /root/.local/share/dagu/logs/<dag>/dag-run_<ts>_<id>/run_<ts>_<id>/<step>.<ts>.out).
latest=$(docker exec dagu sh -c "ls -1dt /root/.local/share/dagu/logs/$dag/dag-run_*/run_* /var/lib/dagu/data/logs/$dag/dag-run_*/run_* 2>/dev/null | head -1")
if [ -z "$latest" ]; then
  latest=$(docker exec dagu sh -c "find /root/.local/share/dagu /var/lib/dagu -maxdepth 6 -type d -name 'run_*' -path '*$dag*' 2>/dev/null | sort | tail -1")
fi
if [ -z "$latest" ]; then echo "(no run log directory found for $dag)"; exit 0; fi
echo "log dir: $latest"
docker exec dagu sh -c "find '$latest' -type f \\( -name '*.out' -o -name '*.err' -o -name '*.log' \\) 2>/dev/null | xargs -r ls -1t 2>/dev/null | head -6" | while read -r f; do
  echo "── $f ──"
  docker exec dagu sh -c "tail -25 '$f'" 2>/dev/null
done
EOF
}

if [ "$MODE" = run ]; then
  echo "═══ Starting $DAG on oci-apps (MAX_REPAIR and the presence re-check apply as declared) ═══"
  # Detached (#2057): a long-held ssh session was reset mid-run on 2026-12-06 (run 47641435954), and a
  # DAG tied to that session's `docker exec` dies with it. Start it inside the container, detached, then
  # poll its status over short ssh calls until it leaves the running state (bounded at ~50 min).
  # shellcheck disable=SC2086
  ssh $SSH_OPTS oci-apps "docker exec -d dagu dagu start $DAG$START_ARGS" || { echo "::error::could not start $DAG"; exit 1; }
  sleep 20
  for _ in $(seq 1 100); do
    # shellcheck disable=SC2086
    st=$(ssh $SSH_OPTS oci-apps "docker exec dagu dagu status $DAG 2>&1 | grep -E '^Result:|Status:|\\[running\\]|\\[(failed|finished|succeeded|success)\\]' | tail -3" 2>/dev/null || echo "status-unreachable")
    echo "[$(date -u +%H:%M:%SZ)] $(printf '%s' "$st" | tr '\n' ' ')"
    # A run still in progress may print "Result: Running"; only a final result ends the wait. If a
    # run was already in progress, dagu refuses the second start and this waits for that one.
    case "$st" in *Result:*[Rr]unning*|*Result:*[Qq]ueued*) ;; *Result:*) break ;; esac
    sleep 30
  done
fi

echo "═══ $DAG report ($MODE) ═══"
report
