#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/scripts/fleet-signal.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2220 fleet signals: cross-repo triggers and verdicts WITHOUT an API token (design: cloud-me-pvt-tasks 4___ASSETS___/2220/plan.md s5).
#
# A sender holding the fleet SSH key (FLEET_SSH_KEY, an account key of the fleet machine user) pushes ONE annotated tag
#   fleet-signal/<event>/<id>     on the target's main head, message = {event, source_repo, source_sha, run_id, payload}
# to the target repo over SSH. A tag push starts the target's `on: push: tags: ['fleet-signal/<event>/**']` workflows (unlike a
# GITHUB_TOKEN push, an SSH push of the machine user is a real push). No commit is made and main is untouched. The receiver reads
# the payload (`read`), and its last always() step pushes the lightweight verdict tag
#   fleet-result/<id>/<workflow>/<success|failure>
# with its own GITHUB_TOKEN (starts nothing) and deletes the signal tag (`result`). A sender that waits polls `git ls-remote` over
# SSH (`wait`): an exact correlation instead of the run-id time windows. `sweep` (daily, in each receiving repo) deletes signal and
# result tags older than 24 h and goes RED on a signal no run consumed, so a lost trigger is visible.
#
# Subcommands
#   send     <owner/repo> <event> <payload-json>        push one signal tag; prints the id (also id=/tag= to $GITHUB_OUTPUT)
#   read     [field]                                    in a receiver: the signal of $GITHUB_REF (whole JSON, or payload.<field>)
#   result   <workflow> <success|failure>               in a receiver: verdict tag + delete the signal; a no-op off a signal ref
#   wait     <owner/repo> <id> <workflow> [timeout] [interval]   exit 0 success, 1 failure, 2 timeout
#   sweep    [max-age-hours]                            in a receiver (cwd = its checkout, origin writable)
#   switch   <event>                                    exit 0 when FLEET_SSH_KEY is set and FLEET_SIGNALS enables <event>
#   dispatch --target R --event E --payload J --legacy repository_dispatch|workflow_dispatch:<file> ...
#            the sender behind the declared switch: signal when `switch` says so, else (or when the signal fails) the OLD API
#            dispatch, byte-for-byte the request and the messages the ship-*-wasm steps send today (see `_legacy`).
#   lint     <workflows-dir>...                         the trust-domain lints of plan s2/s5 (RED on violation)
#   known-hosts                                         print the path of the pinned github.com host keys
#
# Secrets: FLEET_SSH_KEY and the legacy token (FLEET_LEGACY_TOKEN) are read from the ENVIRONMENT only, never from an argument.
# The key is written with umask 077 under /dev/shm (printf '%s\n': the secrets sync strips the trailing newline OpenSSH needs),
# validated with ssh-keygen -y (output discarded), unset from the environment, used only through GIT_SSH_COMMAND with
# IdentitiesOnly=yes against the PINNED host keys (fleet-github-known-hosts.conf, StrictHostKeyChecking=yes), and shredded on exit.
# The legacy token reaches curl through a 0600 header file (-H @file), never through argv. Nothing secret is ever printed.
# Payloads are public in public repos: names and SHAs only; a payload with a credential-shaped value is refused.
# Constraints: one tag per push (GitHub creates no push event for more than three tags at once); path filters do not apply to tag
# pushes; a receiver must not emit the event it consumes (`lint`).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KNOWN_HOSTS="${FLEET_SIGNAL_KNOWN_HOSTS:-$HERE/fleet-github-known-hosts.conf}"
BRANCH="${FLEET_SIGNAL_BRANCH:-main}"
TAGGER_NAME="fleet-signal"
TAGGER_EMAIL="41898282+github-actions[bot]@users.noreply.github.com"

die()  { printf '::error::fleet-signal: %s\n' "$*" >&2; exit 1; }
warn() { printf '::warning::%s\n' "$*"; }
out()  { [ -n "${GITHUB_OUTPUT:-}" ] && printf '%s=%s\n' "$1" "$2" >> "$GITHUB_OUTPUT" || true; }

_W=""
_cleanup() {
  if [ -n "$_W" ] && [ -d "$_W" ]; then
    find "$_W" -type f -exec shred -u {} + 2>/dev/null || true
    rm -rf "$_W"
  fi
}
trap _cleanup EXIT
# work dir in RAM (FLEET_SIGNAL_SHM: the unit test points it into its own temp dir so a mutant cannot leave keys in /dev/shm)
_work() { [ -n "$_W" ] || { umask 077; _W="$(mktemp -d -p "${FLEET_SIGNAL_SHM:-/dev/shm}" 2>/dev/null || mktemp -d)"; }; }

_valid_repo()  { [[ "$1" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || die "not an owner/repo: $1"; }
_valid_event() { [[ "$1" =~ ^_?[a-z0-9][a-z0-9-]{0,62}$ ]] && [ "$1" != "off" ] && [ "$1" != "on" ] && [ "$1" != "all" ] || die "not an event name: $1"; }
_valid_id()    { [[ "$1" =~ ^[0-9]{8}T[0-9]{6}Z-[A-Za-z0-9._-]+$ ]] || die "not a signal id: $1"; }
_valid_wf()    { [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$ ]] || die "not a workflow name: $1"; }

# The remote of a fleet repo: GitHub over SSH. FLEET_SIGNAL_TEST_URL_BASE maps owner/repo to <base>owner/repo.git (the unit test's
# local bare repos); it carries no credential and only changes where git connects.
_url() { printf '%s%s.git' "${FLEET_SIGNAL_TEST_URL_BASE:-git@github.com:}" "$1"; }

# Write the key, prove it parses, drop it from the environment, and point git at it. Never prints it.
_ssh() {
  [ -n "${FLEET_SSH_KEY:-}" ] || die "FLEET_SSH_KEY is not set (the fleet identity is not live yet: owner steps 1, 2 and 4 of #2220)"
  [ -s "$KNOWN_HOSTS" ] || die "pinned host keys missing: $KNOWN_HOSTS"
  _work
  printf '%s\n' "$FLEET_SSH_KEY" > "$_W/id"
  chmod 600 "$_W/id"
  unset FLEET_SSH_KEY
  ssh-keygen -y -f "$_W/id" >/dev/null 2>&1 || die "FLEET_SSH_KEY is not a usable private key"
  export GIT_SSH_COMMAND="ssh -i $_W/id -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile=$KNOWN_HOSTS"
  export GIT_TERMINAL_PROMPT=0
}

# Refuse a payload that is not one JSON object or that carries a credential-shaped value (payloads are public in public repos).
_payload_ok() {
  python3 - "$1" <<'PY'
import json, re, sys
try:
    p = json.loads(sys.argv[1])
except ValueError:
    sys.exit("::error::fleet-signal: the payload is not JSON")
if not isinstance(p, dict):
    sys.exit("::error::fleet-signal: the payload must be one JSON object")
pat = re.compile(r"(gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|-----BEGIN [A-Z ]*PRIVATE KEY|AGE-SECRET-KEY-|"
                 r"xox[abprs]-[A-Za-z0-9-]{10,}|AKIA[0-9A-Z]{16}|sk-[A-Za-z0-9_-]{20,}|eyJ[A-Za-z0-9_-]{10,}\.eyJ)")
def walk(v, path):
    if isinstance(v, dict):
        for k, x in v.items():
            walk(x, f"{path}.{k}")
    elif isinstance(v, list):
        for i, x in enumerate(v):
            walk(x, f"{path}[{i}]")
    elif isinstance(v, str):
        hexsha = re.fullmatch(r"[0-9a-f]{7,64}", v) is not None
        entropic = len(v) >= 32 and not hexsha and re.fullmatch(r"[A-Za-z0-9+/=_-]+", v) is not None \
            and re.search(r"[A-Z]", v) and re.search(r"[a-z]", v) and re.search(r"[0-9]", v)
        if pat.search(v) or entropic:
            sys.exit(f"::error::fleet-signal: payload field {path} looks like a credential; a signal carries names and SHAs only")
walk(p, "payload")
PY
}

cmd_known_hosts() { printf '%s\n' "$KNOWN_HOSTS"; }

cmd_switch() {
  local ev="${1:?usage: switch <event>}"
  _valid_event "$ev"
  [ -n "${FLEET_SSH_KEY:-}" ] || return 1
  case ",${FLEET_SIGNALS:-}," in
    ",on,"|",all,") return 0 ;;
    *",$ev,"*) return 0 ;;
  esac
  return 1
}

cmd_send() {
  local target="${1:?usage: send <owner/repo> <event> <payload-json>}" event="${2:?event}" payload="${3:?payload}"
  _valid_repo "$target"; _valid_event "$event"; _payload_ok "$payload"
  _ssh
  local src="${GITHUB_REPOSITORY:-local/unknown}" ts id tag url
  ts="$(date -u +%Y%m%dT%H%M%SZ)"
  id="$ts-${src#*/}-${GITHUB_RUN_ID:-0}-${GITHUB_RUN_ATTEMPT:-1}-$(od -An -N3 -tx1 /dev/urandom | tr -d ' \n')"
  _valid_id "$id"
  tag="fleet-signal/$event/$id"
  url="$(_url "$target")"
  python3 - "$event" "$src" "${GITHUB_SHA:-}" "${GITHUB_RUN_ID:-}" "$payload" > "$_W/msg" <<'PY'
import json, sys
e, s, sha, run, p = sys.argv[1:6]
print(json.dumps({"event": e, "source_repo": s, "source_sha": sha, "run_id": run, "payload": json.loads(p)}, sort_keys=True, separators=(",", ":")))
PY
  git init -q "$_W/r"
  git -C "$_W/r" fetch -q --depth 1 --filter=blob:none --no-tags "$url" "+refs/heads/$BRANCH:refs/remotes/t/$BRANCH" 2>"$_W/err" \
    || { sed 's/^/  /' "$_W/err" >&2; die "cannot fetch $target $BRANCH (is the machine user a collaborator of $target?)"; }
  git -C "$_W/r" -c user.name="$TAGGER_NAME" -c user.email="$TAGGER_EMAIL" tag -a -F "$_W/msg" "$tag" "refs/remotes/t/$BRANCH"
  # exactly ONE ref per push: GitHub drops the push event when more than three tags arrive at once
  git -C "$_W/r" push -q "$url" "refs/tags/$tag:refs/tags/$tag" 2>"$_W/err" \
    || { sed 's/^/  /' "$_W/err" >&2; die "push of $tag to $target refused"; }
  out id "$id"; out tag "$tag"
  printf '%s\n' "$id"
}

_signal_ref() {
  local ref="${GITHUB_REF:-}"
  [[ "$ref" =~ ^refs/tags/fleet-signal/(_?[a-z0-9][a-z0-9-]*)/([0-9]{8}T[0-9]{6}Z-[A-Za-z0-9._-]+)$ ]] || return 1
  SIG_EVENT="${BASH_REMATCH[1]}"; SIG_ID="${BASH_REMATCH[2]}"; SIG_REF="$ref"
}

cmd_read() {
  _signal_ref || die "GITHUB_REF is not a fleet-signal tag: ${GITHUB_REF:-<unset>}"
  # actions/checkout can flatten an annotated tag into a lightweight one: fetch the tag object itself
  git fetch -q --force origin "+$SIG_REF:$SIG_REF"
  [ "$(git cat-file -t "$SIG_REF")" = "tag" ] || die "$SIG_REF is not an annotated tag (a signal is always annotated)"
  local msg
  msg="$(git for-each-ref --format='%(contents)' "$SIG_REF")"
  python3 - "$SIG_EVENT" "$SIG_ID" "${FLEET_SIGNAL_EXPECT_EVENT:-}" "${1:-}" "$msg" "${GITHUB_OUTPUT:-}" <<'PY'
import json, sys
event, sid, expect, field, msg, gho = sys.argv[1:7]
try:
    m = json.loads(msg.strip())
except ValueError:
    sys.exit("::error::fleet-signal: the signal message is not JSON")
if not isinstance(m, dict) or m.get("event") != event or not isinstance(m.get("payload"), dict):
    sys.exit(f"::error::fleet-signal: the message does not belong to event {event}")
if expect and expect != event:
    sys.exit(f"::error::fleet-signal: this workflow consumes {expect}, the tag is {event}")
if gho:
    with open(gho, "a") as f:
        f.write(f"id={sid}\nevent={event}\nsource_repo={m.get('source_repo', '')}\nsource_sha={m.get('source_sha', '')}\n")
        f.write("payload=" + json.dumps(m["payload"], sort_keys=True, separators=(",", ":")) + "\n")
if field:
    v = m["payload"].get(field)
    if v is None:
        sys.exit(f"::error::fleet-signal: payload has no field {field}")
    print(v if isinstance(v, str) else json.dumps(v, sort_keys=True, separators=(",", ":")))
else:
    print(json.dumps(m, sort_keys=True, separators=(",", ":")))
PY
}

cmd_result() {
  local wf="${1:?usage: result <workflow> <success|failure>}" verdict="${2:?verdict}"
  _valid_wf "$wf"
  case "$verdict" in success|failure) ;; cancelled|skipped) verdict=failure ;; *) die "verdict must be success or failure: $verdict" ;; esac
  if ! _signal_ref; then
    echo "fleet-signal: not started by a signal (${GITHUB_REF:-<unset>}): no verdict tag"
    return 0
  fi
  git fetch -q --force origin "+$SIG_REF:$SIG_REF" 2>/dev/null || true
  local sha
  sha="$(git rev-parse -q --verify "$SIG_REF^{commit}" 2>/dev/null || git rev-parse HEAD)"
  git push -q origin "$sha:refs/tags/fleet-result/$SIG_ID/$wf/$verdict"
  git push -q origin ":$SIG_REF" 2>/dev/null || echo "fleet-signal: $SIG_REF already gone"
  out result "fleet-result/$SIG_ID/$wf/$verdict"
  echo "fleet-signal: verdict $verdict for $SIG_ID ($wf)"
}

cmd_wait() {
  local target="${1:?usage: wait <owner/repo> <id> <workflow> [timeout] [interval]}" id="${2:?id}" wf="${3:?workflow}"
  local timeout="${4:-1800}" interval="${5:-15}" deadline line
  _valid_repo "$target"; _valid_id "$id"; _valid_wf "$wf"
  _ssh
  deadline=$(( $(date +%s) + timeout ))
  while :; do
    line="$(git ls-remote "$(_url "$target")" "refs/tags/fleet-result/$id/$wf/*" 2>"$_W/err" | head -1 || true)"
    case "$line" in
      */success) echo "fleet-signal: $target $wf succeeded for $id"; return 0 ;;
      */failure) echo "::error::fleet-signal: $target $wf FAILED for $id"; return 1 ;;
    esac
    [ "$(date +%s)" -lt "$deadline" ] || { echo "::error::fleet-signal: no verdict from $target $wf for $id within ${timeout}s"; return 2; }
    sleep "$interval"
  done
}

cmd_sweep() {
  local max_h="${1:-24}" now
  now="${FLEET_SIGNAL_NOW:-$(date +%s)}"
  git ls-remote --refs origin 'refs/tags/fleet-signal/*' 'refs/tags/fleet-result/*' | awk '{print $2}' > "${TMPDIR:-/tmp}/fleet-sweep.$$"
  python3 - "$now" "$max_h" "${TMPDIR:-/tmp}/fleet-sweep.$$" <<'PY' > "${TMPDIR:-/tmp}/fleet-sweep.$$.plan"
import datetime, re, sys
now, max_h, path = int(sys.argv[1]), float(sys.argv[2]), sys.argv[3]
refs = [l.strip() for l in open(path) if l.strip()]
def age(i):
    t = datetime.datetime.strptime(i[:16], "%Y%m%dT%H%M%SZ").replace(tzinfo=datetime.timezone.utc)
    return (now - t.timestamp()) / 3600
results = {m.group(1) for r in refs if (m := re.fullmatch(r"refs/tags/fleet-result/([^/]+)/[^/]+/(success|failure)", r))}
for r in refs:
    m = re.fullmatch(r"refs/tags/fleet-(signal)/[^/]+/([^/]+)|refs/tags/fleet-(result)/([^/]+)/.*", r)
    if not m:
        continue
    i = m.group(2) or m.group(4)
    try:
        a = age(i)
    except ValueError:
        print(f"bad {r}"); continue
    if a < max_h:
        continue
    print(f"del {r}")
    if m.group(1) and i not in results:
        print(f"lost {r}")
PY
  rm -f "${TMPDIR:-/tmp}/fleet-sweep.$$"
  local p="${TMPDIR:-/tmp}/fleet-sweep.$$.plan" lost=0 n=0 batch=() r
  while read -r kind r; do
    case "$kind" in
      del) batch+=(":$r"); n=$((n+1)) ;;
      lost) echo "::error::fleet-signal: $r was never consumed (no fleet-result tag): a lost trigger"; lost=1 ;;
      bad) echo "::warning::fleet-signal: $r has no parseable timestamp; left in place" ;;
    esac
    if [ "${#batch[@]}" -ge 50 ]; then git push -q origin "${batch[@]}"; batch=(); fi
  done < "$p"
  rm -f "$p"
  [ "${#batch[@]}" -eq 0 ] || git push -q origin "${batch[@]}"
  echo "fleet-signal: sweep removed $n tag(s) older than ${max_h}h"
  return "$lost"
}

# The OLD dispatch, exactly as the ship-*-wasm steps do it today (#2212): same URL, same body bytes, same headers, same curl
# flags, same messages, same exit semantics. Only the token's route differs: a 0600 header file instead of an argv string.
_legacy() {
  local kind="$1" target="$2" event="$3" payload="$4" body="$5" strict="$6" tname="$7" missing="$8" okn="$9" failn="${10}"
  local url code
  if [ -z "${FLEET_LEGACY_TOKEN:-}" ]; then
    echo "::warning::$tname is not set: $missing"
    out sent none
    return 0
  fi
  _work
  printf 'Authorization: Bearer %s\nAccept: application/vnd.github+json\n' "$FLEET_LEGACY_TOKEN" > "$_W/h"
  case "$kind" in
    repository_dispatch)
      url="https://api.github.com/repos/$target/dispatches"
      body="{\"event_type\":\"$event\",\"client_payload\":$payload}" ;;
    workflow_dispatch:*)
      url="https://api.github.com/repos/$target/actions/workflows/${kind#workflow_dispatch:}/dispatches"
      [ -n "$body" ] || body='{"ref":"main"}' ;;
    *) die "unknown legacy dispatch kind: $kind" ;;
  esac
  out sent legacy
  if [ "$strict" = "true" ]; then
    curl -fsS -X POST -H @"$_W/h" "$url" -d "$body"
    [ -z "$okn" ] || echo "$okn"
    return 0
  fi
  curl -sS -o /dev/null -w '%{http_code}' -X POST -H @"$_W/h" "$url" -d "$body" > "$_W/code" || true
  code="$(cat "$_W/code")"
  case "$code" in
    204) [ -z "$okn" ] || echo "$okn" ;;
    *) echo "::warning::${failn//\{code\}/$code}" ;;
  esac
  return 0
}

cmd_dispatch() {
  local target="" event="" payload="{}" sevent="" spayload="" legacy="" body="" strict="" tname="" missing="" okn="" failn=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --target) target="$2" ;;           --event) event="$2" ;;          --payload) payload="$2" ;;
      --signal-event) sevent="$2" ;;     --signal-payload) spayload="$2" ;;
      --legacy) legacy="$2" ;;           --legacy-body) body="$2" ;;     --strict) strict="$2" ;;
      --legacy-token-name) tname="$2" ;; --missing-note) missing="$2" ;;
      --ok-note) okn="$2" ;;             --failed-note) failn="$2" ;;
      *) die "dispatch: unknown option $1" ;;
    esac
    shift 2
  done
  _valid_repo "$target"; [ -n "$event" ] || die "dispatch: --event is required"
  [ -n "$legacy" ] || die "dispatch: --legacy is required (repository_dispatch or workflow_dispatch:<file>)"
  [ -n "$tname" ] || die "dispatch: --legacy-token-name is required"
  [ -n "$missing" ] || die "dispatch: --missing-note is required"
  [ -n "$sevent" ] || sevent="$event"
  [ -n "$spayload" ] || spayload="$payload"
  if [ -z "$strict" ]; then case "$legacy" in repository_dispatch) strict=true ;; *) strict=false ;; esac; fi
  if cmd_switch "$sevent"; then
    local id
    if id="$( (_W=""; trap _cleanup EXIT; cmd_send "$target" "$sevent" "$spayload") )"; then
      echo "fleet signal fleet-signal/$sevent/$id sent to $target (#2220)"
      out sent signal; out id "$id"
      return 0
    fi
    warn "fleet signal $sevent to $target failed: falling back to the $tname dispatch"
  fi
  unset FLEET_SSH_KEY
  _legacy "$legacy" "$target" "$event" "$payload" "$body" "$strict" "$tname" "$missing" "$okn" "$failn"
}

cmd_lint() {
  [ $# -gt 0 ] || die "usage: lint <workflows-dir>..."
  python3 - "$@" <<'PY'
import os, re, sys
bad = 0
def err(f, msg):
    global bad
    bad += 1
    print(f"::error file={f}::fleet-ssh lint: {msg}")
files = []
for d in sys.argv[1:]:
    for root, _, names in os.walk(d):
        files += [os.path.join(root, n) for n in sorted(names) if n.endswith((".yml", ".yaml"))]
for f in sorted(files):
    t = open(f, errors="replace").read()
    code = "\n".join(l for l in t.splitlines() if not l.lstrip().startswith("#"))
    holds = "FLEET_SSH_KEY" in code
    if holds:
        if re.search(r"(?m)^\s*pull_request_target\s*:|^\s*on\s*:\s*\[?[^\n]*pull_request_target|^\s*-\s*pull_request_target\b", code):
            err(f, "FLEET_SSH_KEY in a workflow triggered by pull_request_target (a fork PR would run with the fleet key)")
        if re.search(r"(?m)^\s*workflow_run\s*:", code):
            err(f, "FLEET_SSH_KEY in a workflow_run workflow (it can be started by a fork PR's run)")
        if re.search(r"ssh-keyscan|StrictHostKeyChecking=(no|accept-new)", code):
            err(f, "ssh-keyscan / StrictHostKeyChecking=no next to the fleet key: use the pinned fleet-github-known-hosts.conf")
        lines = code.splitlines()
        for i, l in enumerate(lines):
            if re.search(r"ssh-key\s*:\s*['\"]?\$\{\{\s*secrets\.FLEET_SSH_KEY", l):
                ind = len(l) - len(l.lstrip())
                if "{" in l.split("ssh-key", 1)[0] or l.lstrip().startswith("with:"):
                    block = l
                else:
                    j = i
                    while j > 0 and not re.match(r"\s*-\s", lines[j]):
                        j -= 1
                    step_ind = len(lines[j]) - len(lines[j].lstrip())
                    k = j + 1
                    while k < len(lines) and (not lines[k].strip() or len(lines[k]) - len(lines[k].lstrip()) > step_ind):
                        k += 1
                    block = "\n".join(lines[j:k])
                if not re.search(r"persist-credentials\s*:\s*false", block):
                    err(f, "a checkout with ssh-key: FLEET_SSH_KEY must set persist-credentials: false")
    consumed = set(re.findall(r"['\"]?fleet-signal/([_a-z0-9][a-z0-9-]*)/\*\*", code))
    sent = set(re.findall(r"fleet-signal\.sh\s+send\s+\S+\s+['\"]?([_a-z0-9][a-z0-9-]*)", code))
    sent |= set(re.findall(r"(?m)^\s*(?:signal_event|event)\s*:\s*['\"]?([_a-z0-9][a-z0-9-]*)['\"]?\s*$", code)) if "fleet-signal" in code and re.search(r"uses:\s*\S*/fleet-signal@", code) else set()
    for e in sorted(consumed & sent):
        err(f, f"receiver of fleet-signal/{e} also emits {e} (a signal loop)")
print(f"fleet-ssh lint: {len(files)} workflow file(s), {bad} violation(s)")
sys.exit(1 if bad else 0)
PY
}

main() {
  local c="${1:-}"; [ $# -gt 0 ] && shift
  case "$c" in
    send) cmd_send "$@" ;;   read) cmd_read "$@" ;;     result) cmd_result "$@" ;;  wait) cmd_wait "$@" ;;
    sweep) cmd_sweep "$@" ;; switch) cmd_switch "$@" ;; dispatch) cmd_dispatch "$@" ;; lint) cmd_lint "$@" ;;
    known-hosts) cmd_known_hosts ;;
    *) sed -n '2,40p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; [ -n "$c" ] && exit 2 || exit 0 ;;
  esac
}
main "$@"
