#!/bin/sh

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : b_infra/nixhm-sudo-oci-analytics/src/pilot/scripts/journal-ntfy.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-nix-homemanager-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# journal-ntfy — Phase 4 (#2111): severity-routed, de-duplicated ntfy publisher.
# Routes journal events to the correct ntfy topic by unit pattern + severity.
# Topics match infra-obs_ntfy/build.json taxonomy (data-driven SoT).
#
# Noise policy (#2111, mirrored by vm-pilotd internal/journalntfy, parity-tested):
#   1. Errors only: two journal streams (err..emerg and warning only). A warning
#      is NOT posted, it stays in the local journal (journalctl -p warning). The
#      exception is a unit that failed, which systemd logs at warning level only:
#      "Failed with result", "start operation timed out", "Dependency failed for"
#      and "Assertion failed for" are routed as errors. This supersedes the
#      earlier #2111 priority-2 posting of warnings.
#   2. policy(): systemd unit-file lint ("Configuration file ... is marked ...",
#      "Unknown key ... in section") and every sub-threshold health_resources
#      event (priority < 4) go to the low-priority logs topic $LOW_TOPIC at
#      priority 2. Nothing is dropped; health_resources keeps threshold events.
#      The same for the errors sshd logs about one client's own pre-auth
#      connection (scanner or peer noise, nothing on this host to fix):
#      kex_exchange_identification, kex_protocol_error and "maximum
#      authentication attempts exceeded". MaxStartups throttling, config,
#      start-up and auth-subsystem errors stay alerts.
#   3. Fingerprint de-duplication: the same unit+topic+normalised message
#      (timestamps, PIDs and numbers masked) posts once per DEDUP_SECONDS (6 h);
#      the next post after the window carries the repeat count.
#   4. Per (unit, topic) rate limit: 1 msg per RATE_SECONDS (unchanged).
#   5. Hourly cap: at most CAP_PER_HOUR posts per VM per hour; priority 5 is
#      never capped. The next post after a capped hour reports how many were held.
#   6. Resolve: a unit failure ("Failed with result", "Failed to start", "timed
#      out") opens a condition; a background check posts "<unit> resolved" to
#      the same topic once the unit is no longer failed and its last result is
#      success (or the unit no longer exists), and clears its fingerprints.
set -eu

NTFY_BASE="${NTFY_BASE:-https://rss.diegonmarcos.com}"
NTFY_WG_BASE="${NTFY_WG_BASE:-http://10.0.0.6:8090}"
# #2198 the declared peer id comes from the unit (Environment=VM); the OS hostname only for a hand run
VM=${VM:-$(hostname -s 2>/dev/null || echo "unknown")}
RATE_DIR="/tmp/journal-ntfy-rate"
RATE_SECONDS="${RATE_SECONDS:-300}"
DEDUP_SECONDS="${DEDUP_SECONDS:-21600}"
CAP_PER_HOUR="${CAP_PER_HOUR:-20}"
LOW_TOPIC="${LOW_TOPIC:-alert_resolve}"
LOW_PRIO=2
RESOLVE_INTERVAL="${RESOLVE_INTERVAL:-120}"

mkdir -p "$RATE_DIR" "$RATE_DIR/fp" "$RATE_DIR/open"

# ntfy_post <priority 1-5> <topic> <title> <body> [extra tags]
ntfy_post() {
  _p="$1"; _t="$2"; _title="$3"; _body="$4"; _tags="journal,$VM${5:+,$5}"
  # the control topic takes only from- tagged posts
  case "$_t,$_tags" in *,*from-*) ;; "${LOW_TOPIC:-alert_resolve}",*) _tags="$_tags,from-logs_journal" ;; esac
  # Try WG-direct first (lower latency), fall back to public edge
  for _base in "$NTFY_WG_BASE" "$NTFY_BASE"; do
    curl -sf --max-time 5 -X POST "$_base/$_t" \
      -H "Title: [$VM] $_title" \
      -H "Priority: $_p" \
      -H "Tags: $_tags" \
      -d "$_body" >/dev/null 2>&1 && return 0 || true
  done
  return 1
}

# Route to the right topic + priority based on unit name pattern and severity.
# Returns: "<priority> <topic>"
route() {
  _unit="$1"; _sev="$2"
  case "$_unit" in
    load-shedder|tier1-watchdog)    echo "5 health_resources" ;;
    wg-quick*|wireguard*)           echo "5 health_mesh" ;;
    docker*|containerd*)            echo "4 health_containers" ;;
    sshd|dropbear|ssh*)             echo "4 health_mesh" ;;
    maddy|stalwart|mail-puller*)    echo "4 health_endpoints" ;;
    caddy|introspect-proxy|authelia) echo "4 health_endpoints" ;;
    crowdsec|fail2ban)              echo "4 sec_audit" ;;
    fluent-bit|log-shipper)         echo "3 health_resources" ;;
    health-agent|evidence-collect*) echo "2 health_resources" ;;
    dagu*)                          echo "3 deploy_ship" ;;
    *)
      # Severity-based fallback for unrecognised units
      case "$_sev" in
        emerg|alert|crit) echo "5 health_resources" ;;
        err)              echo "4 health_resources" ;;
        *)                echo "3 health_resources" ;;
      esac
      ;;
  esac
}

# Noise policy on top of route(). Prints "<priority> <topic>".
# policy <priority> <topic> <line>
policy() {
  _pp="$1"; _pt="$2"; _pl="$3"
  case "$_pl" in
    *"Configuration file "*" is marked "*|*"Unknown key "*" in section "*|*"Unknown key name "*" in section "*)
      echo "$LOW_PRIO $LOW_TOPIC"; return ;;
    *" sshd"*"]: error: kex_exchange_identification: "*|*" sshd"*"]: error: kex_protocol_error: "*|*" sshd"*"]: error: maximum authentication attempts exceeded "*)
      echo "$LOW_PRIO $LOW_TOPIC"; return ;;
  esac
  if [ "$_pt" = "health_resources" ] && [ "$_pp" -lt 4 ]; then
    echo "$LOW_PRIO $LOW_TOPIC"; return
  fi
  echo "$_pp $_pt"
}

# Fingerprint text: drop the short-precise timestamp, mask PIDs and numbers.
normalise() {
  printf '%s' "$1" | sed -E 's/^[A-Z][a-z]{2} [ 0-9]{2} [0-9:.]+ //; s/\[[0-9]+\]//g; s/[0-9]+/N/g'
}

# safe <text>: a file-name-safe key
safe() { printf '%s' "$1" | tr -c 'A-Za-z0-9._-' '_'; }

# Resolve loop: closes open unit-failure conditions once the unit is healthy.
resolver() {
  while sleep "$RESOLVE_INTERVAL"; do
    for _f in "$RATE_DIR"/open/*; do
      [ -f "$_f" ] || continue
      read -r _u _t _since < "$_f" || continue
      _load=$(systemctl show -p LoadState --value "$_u.service" 2>/dev/null || echo unknown)
      _st=$(systemctl show -p ActiveState --value "$_u.service" 2>/dev/null || echo unknown)
      _res=$(systemctl show -p Result --value "$_u.service" 2>/dev/null || echo unknown)
      if [ "$_load" != "not-found" ]; then
        case "$_st" in failed|activating|deactivating|unknown) continue ;; esac
        [ "$_res" = "success" ] || continue
      fi
      # errors only: a resolve goes to the info topic, tagged so Cloud Chat still resolves the error post in $_t
      ntfy_post 2 "${INFO_TOPIC:-alert_resolve}" "$_u resolved" "$_u.service is $_st (load $_load, result $_res); failure first seen $(date -u -d "@$_since" '+%Y-%m-%d %H:%M UTC' 2>/dev/null || echo "$_since")." "white_check_mark,from-$_t" || continue
      rm -f "$_f" "$RATE_DIR/fp/$(safe "$_u")__"*
    done
  done
}

# Tail errors and warnings as two streams so the severity is the journal's own
# PRIORITY (W = warning, E = err..emerg); -n 0 = only new entries, so a restart
# never re-posts the last lines. The warning stream is read only for the unit
# failures systemd logs at that level (noise policy 1); every other warning is dropped.
# tag <E|W>: prefix each line as it arrives. A shell read loop, not awk: mawk (the
# Ubuntu awk) block-buffers a piped stdin, which held alerts until 4 KB had queued.
tag() { while IFS= read -r _l; do printf '%s %s\n' "$1" "$_l"; done; }

resolver >/dev/null 2>&1 &
RESOLVER_PID=$!
{
  journalctl -p 0..3 -f -n 0 --no-hostname -o short-precise 2>/dev/null | tag E &
  journalctl -p 4..4 -f -n 0 --no-hostname -o short-precise 2>/dev/null | tag W
  wait
} | \
while IFS= read -r tagged; do
  jsev=${tagged%% *}; line=${tagged#* }
  # Errors only: of the warnings, keep a failed unit (systemd has no higher level for it).
  funit=""
  if [ "$jsev" = "W" ]; then
    case "$line" in
      *"Failed with result "*|*"start operation timed out"*|*"Dependency failed for "*|*"Assertion failed for "*)
        funit=$(printf '%s' "$line" | grep -oE '[A-Za-z0-9@._-]+[.]service' | head -1 || true) ;;
      *) continue ;;
    esac
  fi
  # #2340: a failed docker START is not posted per attempt; the unit's OnFailure
  # posts one alert with the cause once systemd stops retrying.
  case "$line" in
    *"docker.service: Failed with result"*|*"Failed to start docker.service"*) continue ;;
  esac
  # Extract unit name from journalctl short-precise format (field ending .service)
  unit=$(printf '%s' "$line" | \
    awk '{for(i=1;i<=NF;i++) if($i ~ /[a-z].*\.service$/) {
      gsub(/\.service$/,"",$i); print $i; exit
    }}')

  # "x.service: Failed with result" has no bare .service field: name the failed unit.
  [ -n "$funit" ] && unit=${funit%.service}
  [ -z "$unit" ] && unit="unknown"

  # Extract severity keyword from line prefix
  sev="err"
  case "$line" in
    *emerg*|*"<0>"*) sev="emerg" ;;
    *alert*|*"<1>"*) sev="alert" ;;
    *crit*|*"<2>"*)  sev="crit"  ;;
    *" err"*|*"<3>"*) sev="err"  ;;
    *warning*|*"<4>"*) sev="warning" ;;
  esac
  # Everything here is an error; keywords only refine err+. A promoted warning is err.
  if [ "$jsev" = "W" ] || [ "$sev" = "warning" ]; then sev="err"; fi

  routing=$(route "$unit" "$sev")
  routing=$(policy "${routing%% *}" "${routing#* }" "$line")
  prio=$(printf '%s' "$routing" | cut -d' ' -f1)
  topic=$(printf '%s' "$routing" | cut -d' ' -f2)
  now=$(date +%s)

  # Unit failure -> open a resolvable condition (named unit only).
  case "$line" in
    *"Failed with result"*|*"Failed to start "*|*"start operation timed out"*)
      funit=$(printf '%s' "$line" | grep -oE '[A-Za-z0-9@._-]+[.]service' | head -1 || true)
      funit=${funit%.service}
      if [ -n "$funit" ] && [ ! -f "$RATE_DIR/open/$(safe "$funit")" ]; then
        printf '%s %s %s\n' "$funit" "$topic" "$now" > "$RATE_DIR/open/$(safe "$funit")"
      fi
      ;;
  esac

  # Fingerprint de-duplication: count repeats inside the window, post once.
  fp=$(printf '%s|%s|%s' "$unit" "$topic" "$(normalise "$line")" | cksum | cut -d' ' -f1)
  fpf="$RATE_DIR/fp/$(safe "$unit")__$fp"
  repeats=0
  if [ -f "$fpf" ]; then
    read -r first cnt < "$fpf" || { first=0; cnt=0; }
    if [ $((now - first)) -lt "$DEDUP_SECONDS" ]; then
      echo "$first $((cnt + 1))" > "$fpf"
      continue
    fi
    repeats=$cnt
  fi

  # Rate limit: per (unit, topic) pair — prevents flooding on repeat errors
  rate_key=$(printf '%s_%s' "$unit" "$topic" | tr '/' '_')
  rate_file="$RATE_DIR/$rate_key"
  if [ -f "$rate_file" ]; then
    last=$(cat "$rate_file" 2>/dev/null || echo 0)
    elapsed=$((now - last))
    [ "$elapsed" -lt "$RATE_SECONDS" ] && continue
  fi
  date +%s > "$rate_file"

  # Hourly cap per VM (priority 5 always passes and still counts).
  hour=$((now / 3600)); ch=0; cc=0; cs=0
  [ -f "$RATE_DIR/cap" ] && read -r ch cc cs < "$RATE_DIR/cap" || true
  held=0
  if [ "$ch" != "$hour" ]; then held=$cs; ch=$hour; cc=0; cs=0; fi
  if [ "$cc" -ge "$CAP_PER_HOUR" ] && [ "$prio" -lt 5 ]; then
    echo "$ch $cc $((cs + 1))" > "$RATE_DIR/cap"
    continue
  fi
  echo "$ch $((cc + 1)) $cs" > "$RATE_DIR/cap"
  if [ "$held" -gt 0 ]; then
    ntfy_post "$LOW_PRIO" "$LOW_TOPIC" "journal-ntfy hourly cap" "$held journal events were held by the hourly cap ($CAP_PER_HOUR per hour) in the previous hour; see journalctl -p warning on $VM." || true
  fi

  echo "$now 0" > "$fpf"
  body="$line"
  [ "$repeats" -gt 0 ] && body="$line
(repeated $repeats more times in the previous $((DEDUP_SECONDS / 3600)) h)"
  ntfy_post "$prio" "$topic" "$unit ($sev)" "$body" || true
done
kill "$RESOLVER_PID" 2>/dev/null || true
