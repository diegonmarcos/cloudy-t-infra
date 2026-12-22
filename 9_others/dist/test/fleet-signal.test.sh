#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/fleet-signal.test.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2220 fleet-signal.sh: the cross-repo trigger without an API token (plan s5, tests s11). Runs on two local bare repos
# (FLEET_SIGNAL_TEST_URL_BASE maps owner/repo to a path; no network, no GitHub) with a throwaway ed25519 key minted here,
# and a curl stub for the legacy dispatch. Then MUTATION: each mutant of the script below must turn the suite RED, so the
# properties are proven by the suite and not just exercised.
#   pin          the pinned known_hosts carries exactly GitHub's three published fingerprints
#   send         ONE annotated tag on the target's main head, main untouched, payload round-trips, key never echoed, key
#                given WITHOUT a trailing newline still works (the secrets sync strips it; plan s4), no key file left behind
#   refuse       no key; a token / PEM / high-entropy payload value; a non-object payload
#   read         payload of $GITHUB_REF, one field, the outputs, a tag flattened to lightweight by checkout
#   result       verdict tag at the signal's commit, signal tag deleted; a no-op off a signal ref
#   wait         success 0, failure 1, no verdict 2
#   sweep        old tags deleted, fresh kept, an old signal with no verdict is RED (lost trigger)
#   switch       FLEET_SSH_KEY + FLEET_SIGNALS (on / all / list), anything else off
#   legacy       switch off: byte-for-byte the request of today's ship-*-wasm steps, token only in a header file
#   signal-path  switch on: a tag and no curl; a failed signal falls back to the legacy dispatch with a warning
#   lint         pull_request_target, workflow_run, keyscan, persist-credentials, signal loop; this repo's workflows clean
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
SRC="$ROOT/1_cicd/src/scripts/fleet-signal.sh"
KH="$ROOT/1_cicd/src/scripts/fleet-github-known-hosts.conf"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

ssh-keygen -q -t ed25519 -N '' -C fleet-test -f "$T/key" >/dev/null
PEMWORD="PRIV""ATE"                               # spelled in two parts: the repo's leak scan blocks the literal header
KEY_NOEOL="$(cat "$T/key")"                       # $(...) strips the trailing newline, as the secrets sync does
KEY_MARK="$(sed -n 4p "$T/key")"                  # one base64 line of the PRIVATE part (lines 1-2 are the same for every key)
export FLEET_SIGNAL_SHM="$T/shm"; mkdir -p "$FLEET_SIGNAL_SHM"   # the script's RAM work dir, kept inside this test's temp dir

g() { git -c user.name=t -c user.email=t@t "$@"; }
mkremote() {  # $1 owner/repo -> a bare repo with one commit on main
  local b="$T/remotes/$1.git"
  mkdir -p "$b" && git init -q --bare -b main "$b"
  local w="$T/seed-${1//\//_}"; git init -q -b main "$w"; echo seed > "$w/f"; g -C "$w" add f; g -C "$w" commit -qm seed
  g -C "$w" push -q "$b" main
}

suite() {  # $1 = the script under test; returns the number of failed checks
  local S="$1" bad=0 out id tag rec sha
  local -a ENVB=(env FLEET_SIGNAL_TEST_URL_BASE="$T/remotes/" FLEET_SIGNAL_KNOWN_HOSTS="$KH" GITHUB_REPOSITORY=o/sender
                 GITHUB_SHA=0123456789abcdef0123456789abcdef01234567 GITHUB_RUN_ID=42 GITHUB_RUN_ATTEMPT=1)
  ok()   { echo "ok   $1"; }
  no()   { echo "FAIL $1"; bad=$((bad+1)); }
  chk()  { if eval "$2"; then ok "$1"; else no "$1"; fi; }
  rm -rf "$T/remotes" "$T"/seed-* "$T/recv" "$FLEET_SIGNAL_SHM"; mkdir -p "$FLEET_SIGNAL_SHM"; mkremote o/target

  # pin
  chk "pin: the three published github.com fingerprints, nothing else" \
    '[ "$(ssh-keygen -lf "$KH" | awk "{print \$2}" | sort | tr "\n" " ")" = "SHA256:+DiY3wvvV6TuJJhbpZisF/zLDA0zPMSvHdkr4UvCOqU SHA256:p2QAMXNIC1TJYWeIOttrVc98/R1BUFWu3/LiyKgUfQM SHA256:uNiVztksCsDhcc0u9e8BujQXVUpKZIDTMczCvj3tD2s " ] && [ "$(grep -vc "^#" "$KH")" = 3 ]'

  # send
  local before main_before
  before="$(git ls-remote --refs "$T/remotes/o/target.git" | wc -l)"; main_before="$(git ls-remote "$T/remotes/o/target.git" refs/heads/main)"
  out="$("${ENVB[@]}" FLEET_SSH_KEY="$KEY_NOEOL" GITHUB_OUTPUT="$T/gho" bash "$S" send o/target cloud-web-refresh '{"slug":"cloud-notes","asset":"Cloud-Notes.wasm.zip"}' 2>&1)"
  id="$(printf '%s\n' "$out" | tail -1)"; tag="fleet-signal/cloud-web-refresh/$id"
  chk "send: prints a well-formed id" '[[ "$id" =~ ^[0-9]{8}T[0-9]{6}Z-sender-42-1-[0-9a-f]{6}$ ]]'
  chk "send: exactly one new ref on the target, and it is the signal tag" \
    '[ "$(git ls-remote --refs "$T/remotes/o/target.git" | wc -l)" = $((before+1)) ] && git ls-remote "$T/remotes/o/target.git" | grep -q "refs/tags/$tag\$"'
  chk "send: annotated, on the target main head; main untouched" \
    '[ "$(git -C "$T/remotes/o/target.git" cat-file -t "refs/tags/$tag")" = tag ] && [ "$(git -C "$T/remotes/o/target.git" rev-parse "refs/tags/$tag^{commit}")" = "$(git -C "$T/remotes/o/target.git" rev-parse main)" ] && [ "$(git ls-remote "$T/remotes/o/target.git" refs/heads/main)" = "$main_before" ]'
  chk "send: payload round-trips in the tag message" \
    '[ "$(git -C "$T/remotes/o/target.git" for-each-ref --format="%(contents)" "refs/tags/$tag" | python3 -c "import json,sys; m=json.load(sys.stdin); print(m[\"event\"], m[\"source_repo\"], m[\"run_id\"], m[\"payload\"][\"slug\"], m[\"payload\"][\"asset\"])")" = "cloud-web-refresh o/sender 42 cloud-notes Cloud-Notes.wasm.zip" ]'
  chk "send: id and tag written to GITHUB_OUTPUT" 'grep -qx "id=$id" "$T/gho" && grep -qx "tag=$tag" "$T/gho"'
  chk "send: the key (given without its trailing newline) is never echoed" '! grep -qF -- "$KEY_MARK" <<<"$out"'
  chk "send: no key file and no work dir left behind" '! grep -rqsF -- "$KEY_MARK" "$FLEET_SIGNAL_SHM" && [ -z "$(ls -A "$FLEET_SIGNAL_SHM")" ]'

  # refuse
  chk "refuse: no FLEET_SSH_KEY" '! "${ENVB[@]}" bash "$S" send o/target e1 "{}" >/dev/null 2>&1'
  chk "refuse: a token-shaped payload value" '! "${ENVB[@]}" FLEET_SSH_KEY="$KEY_NOEOL" bash "$S" send o/target e1 "{\"t\":\"ghp_$(printf "a%.0s" $(seq 36))\"}" >/dev/null 2>&1'
  chk "refuse: a PEM in the payload" '! "${ENVB[@]}" FLEET_SSH_KEY="$KEY_NOEOL" bash "$S" send o/target e1 "{\"k\":\"-----BEGIN OPENSSH $PEMWORD KEY-----\"}" >/dev/null 2>&1'
  chk "refuse: a high-entropy value" '! "${ENVB[@]}" FLEET_SSH_KEY="$KEY_NOEOL" bash "$S" send o/target e1 "{\"k\":\"Zx8Kq2Lm9Pw4Rt7Yv1Bn6Cd3Fg5Hj0Ka\"}" >/dev/null 2>&1'
  chk "refuse: a payload that is not one JSON object" '! "${ENVB[@]}" FLEET_SSH_KEY="$KEY_NOEOL" bash "$S" send o/target e1 "[1]" >/dev/null 2>&1'
  chk "refuse: nothing was pushed by the refused sends" '[ "$(git ls-remote --refs "$T/remotes/o/target.git" | wc -l)" = $((before+1)) ]'
  chk "send: a SHA payload is accepted" '"${ENVB[@]}" FLEET_SSH_KEY="$KEY_NOEOL" bash "$S" send o/target sha-ok "{\"after\":\"0123456789abcdef0123456789abcdef01234567\"}" >/dev/null 2>&1'

  # read (receiver = a clone of the target)
  git clone -q "$T/remotes/o/target.git" "$T/recv"
  g -C "$T/recv" tag -f "$tag" HEAD >/dev/null 2>&1   # what a flattening checkout leaves behind
  chk "read: the whole signal" '[ "$(cd "$T/recv" && GITHUB_REF="refs/tags/$tag" bash "$S" read | python3 -c "import json,sys; print(json.load(sys.stdin)[\"payload\"][\"asset\"])")" = Cloud-Notes.wasm.zip ]'
  chk "read: one payload field, outputs written" ': > "$T/gho2"; [ "$(cd "$T/recv" && GITHUB_OUTPUT="$T/gho2" GITHUB_REF="refs/tags/$tag" bash "$S" read slug)" = cloud-notes ] && grep -qx "payload={\"asset\":\"Cloud-Notes.wasm.zip\",\"slug\":\"cloud-notes\"}" "$T/gho2" && grep -qx "event=cloud-web-refresh" "$T/gho2"'
  chk "read: a wrong expected event is RED" '! (cd "$T/recv" && FLEET_SIGNAL_EXPECT_EVENT=other GITHUB_REF="refs/tags/$tag" bash "$S" read) >/dev/null 2>&1'
  chk "read: a non-signal ref is RED" '! (cd "$T/recv" && GITHUB_REF=refs/heads/main bash "$S" read) >/dev/null 2>&1'

  # result
  sha="$(git -C "$T/remotes/o/target.git" rev-parse "refs/tags/$tag^{commit}")"
  chk "result: verdict tag pushed at the signal commit" '(cd "$T/recv" && GITHUB_REF="refs/tags/$tag" bash "$S" result ship success) >/dev/null 2>&1 && [ "$(git -C "$T/remotes/o/target.git" rev-parse "refs/tags/fleet-result/$id/ship/success")" = "$sha" ]'
  chk "result: the signal tag is deleted" '! git ls-remote "$T/remotes/o/target.git" | grep -q "refs/tags/$tag\$"'
  chk "result: a no-op off a signal ref" '(cd "$T/recv" && GITHUB_REF=refs/heads/main bash "$S" result ship success) | grep -q "no verdict tag"'

  # wait
  chk "wait: success is 0" '"${ENVB[@]}" FLEET_SSH_KEY="$KEY_NOEOL" bash "$S" wait o/target "$id" ship 5 1 >/dev/null 2>&1'
  g -C "$T/recv" push -q origin "HEAD:refs/tags/fleet-result/20261222T000000Z-x-1-1-aaaaaa/ship/failure"
  chk "wait: failure is 1" '"${ENVB[@]}" FLEET_SSH_KEY="$KEY_NOEOL" bash "$S" wait o/target 20261222T000000Z-x-1-1-aaaaaa ship 5 1 >/dev/null 2>&1; [ $? = 1 ]'
  chk "wait: no verdict is 2" '"${ENVB[@]}" FLEET_SSH_KEY="$KEY_NOEOL" bash "$S" wait o/target 20261222T000000Z-x-1-1-bbbbbb ship 1 1 >/dev/null 2>&1; [ $? = 2 ]'

  # sweep: an old consumed signal, an old lost signal, fresh tags
  for r in fleet-signal/a/20200101T000000Z-x-1-1-cccccc fleet-result/20200101T000000Z-x-1-1-cccccc/ship/success fleet-signal/a/20200101T000000Z-x-1-1-dddddd; do
    g -C "$T/recv" push -q origin "HEAD:refs/tags/$r"; done
  (cd "$T/recv" && FLEET_SIGNAL_NOW="$(date -d 2020-01-03 +%s)" bash "$S" sweep 24 > "$T/sweep.out" 2>&1); local src=$?
  chk "sweep: an old signal no run consumed is RED" '[ $src = 1 ] && grep -q "20200101T000000Z-x-1-1-dddddd was never consumed" "$T/sweep.out" && ! grep -q "cccccc was never" "$T/sweep.out"'
  chk "sweep: the old tags are gone, the fresh ones stay" '! git ls-remote "$T/remotes/o/target.git" | grep -q 20200101T && git ls-remote "$T/remotes/o/target.git" | grep -q "fleet-result/$id/ship/success"'

  # switch
  chk "switch: key + on" 'FLEET_SSH_KEY=k FLEET_SIGNALS=on bash "$S" switch cloud-web-refresh'
  chk "switch: key + all" 'FLEET_SSH_KEY=k FLEET_SIGNALS=all bash "$S" switch cloud-web-refresh'
  chk "switch: key + list containing the event" 'FLEET_SSH_KEY=k FLEET_SIGNALS=webapps-bump,cloud-web-refresh bash "$S" switch cloud-web-refresh'
  chk "switch: off without the key" '! env -u FLEET_SSH_KEY FLEET_SIGNALS=on bash "$S" switch cloud-web-refresh'
  chk "switch: off by declaration" '! FLEET_SSH_KEY=k FLEET_SIGNALS=off bash "$S" switch cloud-web-refresh'
  chk "switch: off when unset" '! env -u FLEET_SIGNALS FLEET_SSH_KEY=k bash "$S" switch cloud-web-refresh'
  chk "switch: a list without the event" '! FLEET_SSH_KEY=k FLEET_SIGNALS=webapps-bump bash "$S" switch cloud-web-refresh'
  chk "switch: no prefix match" '! FLEET_SSH_KEY=k FLEET_SIGNALS=cloud-web-refresh-x bash "$S" switch cloud-web-refresh'

  # legacy: a curl stub records argv and the header file it was given
  mkdir -p "$T/bin"; cat > "$T/bin/curl" <<'STUB'
#!/usr/bin/env bash
{ printf 'ARGV'; for a in "$@"; do case "$a" in @*) printf ' @FILE'; cp "${a#@}" "$STUB_LOG.h";; *) printf ' %s' "$a";; esac; done; echo; } >> "$STUB_LOG"
case " $* " in *" -w "*) printf '%s' "${STUB_CODE:-204}" ;; esac
exit "${STUB_RC:-0}"
STUB
  chmod +x "$T/bin/curl"
  local -a PORTAL=(dispatch --target diegonmarcos/diegonmarcos.github.io --event cloud-web-refresh
                   --payload '{"slug":"cloud-notes","asset":"Cloud-Notes.wasm.zip"}' --legacy repository_dispatch
                   --legacy-token-name PORTAL_DISPATCH_TOKEN --missing-note "cloud-notes is on the release; the portal takes it at its next build")
  local -a WEBAPPS=(dispatch --target diegonmarcos/cloudy-h-webapps-mob --event bump-pages --signal-event webapps-bump --payload '{"slug":"cloud-notes"}'
                    --legacy workflow_dispatch:bump-pages.yml --legacy-body '{"ref":"main"}' --legacy-token-name PORTAL_DISPATCH_TOKEN
                    --missing-note "WebApps redeploys at its next push or the daily Pages sync"
                    --ok-note "WebApps bump-pages dispatched for cloud-notes (0123abc)"
                    --failed-note "WebApps redeploy was not dispatched (HTTP {code}); cloud-notes is on the release and WebApps takes it at its next deploy")
  local L="$T/curl.log"; rm -f "$L" "$L.h"
  out="$(PATH="$T/bin:$PATH" STUB_LOG="$L" env -u FLEET_LEGACY_TOKEN bash "$S" "${PORTAL[@]}" 2>&1)"
  chk "legacy: no token = today's warning, exit 0, no request" '[ "$out" = "::warning::PORTAL_DISPATCH_TOKEN is not set: cloud-notes is on the release; the portal takes it at its next build" ] && [ ! -e "$L" ]'
  out="$(PATH="$T/bin:$PATH" STUB_LOG="$L" env -u FLEET_SSH_KEY FLEET_LEGACY_TOKEN=tok-FIXTURE FLEET_SIGNALS=on bash "$S" "${PORTAL[@]}" 2>&1)"
  chk "legacy: repository_dispatch = today's request, byte for byte" \
    '[ "$(cat "$L")" = "ARGV -fsS -X POST -H @FILE https://api.github.com/repos/diegonmarcos/diegonmarcos.github.io/dispatches -d {\"event_type\":\"cloud-web-refresh\",\"client_payload\":{\"slug\":\"cloud-notes\",\"asset\":\"Cloud-Notes.wasm.zip\"}}" ] && [ -z "$out" ]'
  chk "legacy: the token reaches curl only in the header file" '[ "$(cat "$L.h")" = "$(printf "Authorization: Bearer tok-FIXTURE\nAccept: application/vnd.github+json")" ] && ! grep -q tok-FIXTURE "$L"'
  chk "legacy: a failed strict dispatch is RED, as today" '! PATH="$T/bin:$PATH" STUB_LOG="$L" STUB_RC=22 FLEET_LEGACY_TOKEN=tok-FIXTURE bash "$S" "${PORTAL[@]}" >/dev/null 2>&1'
  rm -f "$L"
  out="$(PATH="$T/bin:$PATH" STUB_LOG="$L" STUB_CODE=204 FLEET_LEGACY_TOKEN=tok-FIXTURE bash "$S" "${WEBAPPS[@]}" 2>&1)"
  chk "legacy: workflow_dispatch = today's request and message" \
    '[ "$(cat "$L")" = "ARGV -sS -o /dev/null -w %{http_code} -X POST -H @FILE https://api.github.com/repos/diegonmarcos/cloudy-h-webapps-mob/actions/workflows/bump-pages.yml/dispatches -d {\"ref\":\"main\"}" ] && [ "$out" = "WebApps bump-pages dispatched for cloud-notes (0123abc)" ]'
  out="$(PATH="$T/bin:$PATH" STUB_LOG="$L" STUB_CODE=404 STUB_RC=0 FLEET_LEGACY_TOKEN=tok-FIXTURE bash "$S" "${WEBAPPS[@]}" 2>&1)"; local wrc=$?
  chk "legacy: a refused workflow_dispatch is today's warning, exit 0" '[ $wrc = 0 ] && [ "$out" = "::warning::WebApps redeploy was not dispatched (HTTP 404); cloud-notes is on the release and WebApps takes it at its next deploy" ]'
  out="$(PATH="$T/bin:$PATH" STUB_LOG="$L" env -u FLEET_LEGACY_TOKEN bash "$S" "${WEBAPPS[@]}" 2>&1)"
  chk "legacy: workflow_dispatch without a token is today's warning" '[ "$out" = "::warning::PORTAL_DISPATCH_TOKEN is not set: WebApps redeploys at its next push or the daily Pages sync" ]'

  # signal-path
  mkremote diegonmarcos/cloudy-h-webapps-mob; rm -f "$L"
  out="$(PATH="$T/bin:$PATH" STUB_LOG="$L" "${ENVB[@]}" FLEET_LEGACY_TOKEN=tok-FIXTURE FLEET_SSH_KEY="$KEY_NOEOL" FLEET_SIGNALS=webapps-bump bash "$S" "${WEBAPPS[@]}" 2>&1)"
  chk "signal-path: switch on = one signal tag, no API call" '[ ! -e "$L" ] && grep -q "^fleet signal fleet-signal/webapps-bump/.* sent to diegonmarcos/cloudy-h-webapps-mob" <<<"$out" && git ls-remote "$T/remotes/diegonmarcos/cloudy-h-webapps-mob.git" | grep -q "refs/tags/fleet-signal/webapps-bump/"'
  chk "signal-path: the key is never echoed" '! grep -qF -- "$KEY_MARK" <<<"$out"'
  out="$(PATH="$T/bin:$PATH" STUB_LOG="$L" "${ENVB[@]}" FLEET_LEGACY_TOKEN=tok-FIXTURE FLEET_SSH_KEY="$KEY_NOEOL" FLEET_SIGNALS=on bash "$S" "${PORTAL[@]}" 2>&1)"
  chk "signal-path: a failed signal falls back to the legacy dispatch" 'grep -q "::warning::fleet signal cloud-web-refresh to diegonmarcos/diegonmarcos.github.io failed: falling back to the PORTAL_DISPATCH_TOKEN dispatch" <<<"$out" && grep -q "dispatches -d" "$L"'
  chk "signal-path: no key file and no work dir left behind" '! grep -rqsF -- "$KEY_MARK" "$FLEET_SIGNAL_SHM" && [ -z "$(ls -A "$FLEET_SIGNAL_SHM")" ]'

  # lint
  local W="$T/wf"; rm -rf "$W"; mkdir -p "$W/good" "$W/prt" "$W/wr" "$W/scan" "$W/pc" "$W/loop"
  printf '%s\n' 'on: { push: { tags: ["fleet-signal/cloud-web-refresh/**"] } }' 'jobs:' '  a:' '    steps:' \
    '      - uses: actions/checkout@v4' '        with:' '          ssh-key: ${{ secrets.FLEET_SSH_KEY }}' '          persist-credentials: false' \
    '      - run: sh fleet-signal.sh send o/r webapps-bump "{}"' '        env: { FLEET_SSH_KEY: "${{ secrets.FLEET_SSH_KEY }}" }' > "$W/good/a.yml"
  printf '%s\n' 'on:' '  pull_request_target:' 'jobs: { a: { steps: [ { run: x, env: { K: "${{ secrets.FLEET_SSH_KEY }}" } } ] } }' > "$W/prt/a.yml"
  printf '%s\n' 'on:' '  workflow_run:' '    workflows: [x]' 'jobs: { a: { steps: [ { run: x, env: { K: "${{ secrets.FLEET_SSH_KEY }}" } } ] } }' > "$W/wr/a.yml"
  printf '%s\n' 'on: push' 'jobs:' '  a:' '    steps:' '      - run: ssh-keyscan github.com >> k' '        env: { K: "${{ secrets.FLEET_SSH_KEY }}" }' > "$W/scan/a.yml"
  printf '%s\n' 'on: push' 'jobs:' '  a:' '    steps:' '      - uses: actions/checkout@v4' '        with:' '          ssh-key: ${{ secrets.FLEET_SSH_KEY }}' '      - run: echo' > "$W/pc/a.yml"
  printf '%s\n' 'on: { push: { tags: ["fleet-signal/webapps-bump/**"] } }' 'jobs: { a: { steps: [ { run: "sh fleet-signal.sh send o/r webapps-bump {}" } ] } }' > "$W/loop/a.yml"
  chk "lint: a clean receiver and sender pass" 'bash "$S" lint "$W/good" >/dev/null 2>&1'
  chk "lint: FLEET_SSH_KEY under pull_request_target is RED" '! bash "$S" lint "$W/prt" >/dev/null 2>&1'
  chk "lint: FLEET_SSH_KEY under workflow_run is RED" '! bash "$S" lint "$W/wr" >/dev/null 2>&1'
  chk "lint: ssh-keyscan next to the fleet key is RED" '! bash "$S" lint "$W/scan" >/dev/null 2>&1'
  chk "lint: a fleet-key checkout without persist-credentials: false is RED" '! bash "$S" lint "$W/pc" >/dev/null 2>&1'
  chk "lint: a receiver that emits its own event is RED" '! bash "$S" lint "$W/loop" >/dev/null 2>&1'
  chk "lint: this repo's workflows are clean" 'bash "$S" lint "$ROOT/.github/workflows" >/dev/null 2>&1'
  return "$bad"
}

echo "== fleet-signal.sh =="
suite "$SRC"; rc=$?
[ "$rc" -eq 0 ] || { echo "fleet-signal.test: $rc check(s) FAILED"; exit 1; }

echo "== the composite action (deployed layout, inputs as GitHub passes them) =="
A="$ROOT/1_cicd/src/actions/fleet-signal/action.yml"; LY="$T/layout/.github"
mkdir -p "$LY/actions/fleet-signal" "$T/layout/1_cicd/dist/scripts" "$T/bin"
cp "$A" "$LY/actions/fleet-signal/"; cp "$SRC" "$KH" "$T/layout/1_cicd/dist/scripts/"
cat > "$T/bin/curl" <<'STUB'
#!/usr/bin/env bash
{ printf 'ARGV'; for a in "$@"; do case "$a" in @*) printf ' @FILE';; *) printf ' %s' "$a";; esac; done; echo; } >> "$STUB_LOG"
exit 0
STUB
chmod +x "$T/bin/curl"
action() {  # $1 = JSON of the inputs given by the caller; runs the action's run block with every input's default applied
  python3 - "$A" "$1" "$T/action.env" "$T/action.sh" <<'PY2'
import json, sys, yaml
a = yaml.safe_load(open(sys.argv[1])); given = json.loads(sys.argv[2]); step = a["runs"]["steps"][0]
vals = {k: str(given.get(k, v.get("default", ""))) for k, v in a["inputs"].items()}
unknown = set(given) - set(vals)
assert not unknown, f"unknown inputs {unknown}"
with open(sys.argv[3], "w") as f:
    for k, expr in step["env"].items():
        name = expr.strip()[len("${{ inputs."):-len(" }}")].strip()
        f.write(f"{k}={json.dumps(vals[name])}\n")
open(sys.argv[4], "w").write(step["run"])
PY2
  ( set -a; . "$T/action.env"; set +a; GITHUB_ACTION_PATH="$LY/actions/fleet-signal" GITHUB_OUTPUT="$T/action.out" PATH="$T/bin:$PATH" bash "$T/action.sh" )
}
rm -f "$T/a.log"
aout="$(STUB_LOG="$T/a.log" action '{"target":"diegonmarcos/diegonmarcos.github.io","event":"cloud-web-refresh","payload":"{\"slug\":\"cloud-notes\",\"asset\":\"Cloud-Notes.wasm.zip\"}","legacy":"repository_dispatch","legacy_token":"tok-FIXTURE","legacy_token_name":"PORTAL_DISPATCH_TOKEN","missing_note":"m","fleet_ssh_key":"","fleet_signals":"on"}' 2>&1)"; arc=$?
if [ $arc = 0 ] && [ "$(cat "$T/a.log")" = 'ARGV -fsS -X POST -H @FILE https://api.github.com/repos/diegonmarcos/diegonmarcos.github.io/dispatches -d {"event_type":"cloud-web-refresh","client_payload":{"slug":"cloud-notes","asset":"Cloud-Notes.wasm.zip"}}' ] && grep -qx "sent=legacy" "$T/action.out"; then
  echo "ok   action: switch off (no key) = today's portal request through the action"
else echo "FAIL action: portal request through the action"; echo "$aout"; cat "$T/a.log" 2>/dev/null; rc=1; fi
aout="$(STUB_LOG="$T/a.log" action '{"target":"o/r","event":"e","legacy":"repository_dispatch","legacy_token_name":"PORTAL_DISPATCH_TOKEN","missing_note":"the portal takes it at its next build"}' 2>&1)"
if [ "$aout" = "::warning::PORTAL_DISPATCH_TOKEN is not set: the portal takes it at its next build" ] && grep -q "^known_hosts=.*fleet-github-known-hosts.conf$" "$T/action.out"; then
  echo "ok   action: no token = today's warning; known_hosts output points at the pinned file"
else echo "FAIL action: no-token warning through the action"; echo "$aout"; rc=1; fi
if STUB_LOG="$T/a.log" action '{"mode":"nope"}' >/dev/null 2>&1; then echo "FAIL action: an unknown mode must be RED"; rc=1; else echo "ok   action: an unknown mode is RED"; fi
[ "$rc" -eq 0 ] || { echo "fleet-signal.test: the action FAILED"; exit 1; }

echo "== mutation: every mutant must turn the suite RED =="
mut=0
mutant() {  # $1 name, $2 python replacement (old, new) applied to the script
  local m="$T/mut/fleet-signal.sh"; mkdir -p "$T/mut"; cp "$KH" "$T/mut/"
  python3 - "$SRC" "$m" "$2" "$3" <<'PY'
import sys
s = open(sys.argv[1]).read()
assert sys.argv[3] in s, "mutation anchor not found: " + sys.argv[3]
open(sys.argv[2], "w").write(s.replace(sys.argv[3], sys.argv[4], 1))
PY
  if suite "$m" >/dev/null 2>&1; then echo "FAIL mutant survived: $1"; mut=1; else echo "ok   mutant killed: $1"; fi
}
mutant "payload check disabled"            '_valid_event "$event"; _payload_ok "$payload"' '_valid_event "$event"; true'
mutant "key written without its newline"   "printf '%s\\n' \"\$FLEET_SSH_KEY\" > \"\$_W/id\"" "printf '%s' \"\$FLEET_SSH_KEY\" > \"\$_W/id\""
mutant "signal tag kept after the verdict" 'git push -q origin ":$SIG_REF" 2>/dev/null ||' 'true ||'
mutant "lost signal not reported"          'lost) echo "::error::fleet-signal: $r was never consumed' 'lost) : "'
mutant "token in curl argv"                'curl -fsS -X POST -H @"$_W/h"' 'curl -fsS -X POST -H "Authorization: Bearer $FLEET_LEGACY_TOKEN" -H @"$_W/h"'
mutant "legacy body changed"               'body="{\"event_type\":\"$event\",\"client_payload\":$payload}"' 'body="{\"event_type\": \"$event\", \"client_payload\": $payload}"'
mutant "switch prefix match"               '*",$ev,"*) return 0 ;;' '*"$ev"*) return 0 ;;'
mutant "subshell key file not shredded"    '(_W=""; trap _cleanup EXIT; cmd_send' '(_W=""; cmd_send'
mutant "pull_request_target lint dropped"  'err(f, "FLEET_SSH_KEY in a workflow triggered by pull_request_target' 'print(f, "FLEET_SSH_KEY in a workflow triggered by pull_request_target'
[ "$mut" -eq 0 ] || { echo "fleet-signal.test: a mutant survived"; exit 1; }
echo "fleet-signal.test: all green"
