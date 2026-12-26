#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/builder-master-fetch.test.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# The builder master is read from cloudy-u-desktop through the retrying helper (#2450). Run 51925354740: every workflow that
# runs a builder dies at this one fetch. A source naming the repo by its pre-rename name, or a fetch that does not retry, is red.
set -u
export PYTHONDONTWRITEBYTECODE=1
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OLD='cloud-infra''-desktop'
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0
ok()  { echo "PASS $1"; }
bad() { echo "FAIL $1"; fail=1; }

# repos.sot.json is a copy of the registry, whose renamed_from alias keeps the old name.
old_name() { grep -rnF --exclude=repos.sot.json --exclude-dir=__pycache__ "$OLD" "$1/1_cicd/src" "$1/1_cloud-configs/src"; }
retries() {
  local a="$1/1_cicd/src/actions/resolve-builder-image/action.yml" h="$1/1_cicd/src/scripts/lint/cloud_ci_fetch.py"
  grep -qF 'default: "diegonmarcos/cloudy-u-desktop"' "$a" \
    && grep -qE 'python3 "[^"]*cloud_ci_fetch\.py" "\$url"' "$a" \
    && ! grep -qE '^[^#]*\b(curl|wget)\b' "$a" \
    && python3 - "$h" <<'PY'
import importlib.util, io, sys, urllib.error
s = importlib.util.spec_from_file_location("f", sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
n = []
class R(io.BytesIO): headers = {}
def opener(req, timeout):
    n.append(1)
    if len(n) < 3:
        raise urllib.error.HTTPError("u", 503, "Backend.max_conn reached", {}, None)
    return R(b"{}")
# a failed fetch raises FetchError, a SystemExit with a message: exit status 1
sys.exit(m.ci_fetch("https://x/build.json", opener=opener, sleep=lambda s: None) != b"{}")
PY
}

old_name "$ROOT" && bad "a source still uses the old repo name" || ok "no source uses the old repo name"
retries "$ROOT" 2>/dev/null && ok "the builder master fetch retries a 503" || bad "the builder master fetch does not retry"

mutant() {  # name, file, sed expression, check that must turn red
  rm -rf "$T/m"; mkdir -p "$T/m/1_cloud-configs"
  cp -r "$ROOT/1_cicd" "$T/m/"; cp -r "$ROOT/1_cloud-configs/src" "$T/m/1_cloud-configs/"
  sed -i "$3" "$T/m/$2"
  if cmp -s "$ROOT/$2" "$T/m/$2"; then bad "mutant '$1' changed nothing"; return; fi
  if "$4" "$T/m" >/dev/null 2>&1; then bad "mutant '$1' survived"; else ok "mutant '$1' is red"; fi
}
no_old_name() { ! old_name "$1"; }
A=1_cicd/src/actions/resolve-builder-image/action.yml
mutant "old-name URL" "$A" "s|diegonmarcos/cloudy-u-desktop|diegonmarcos/$OLD|" no_old_name
mutant "bare curl instead of the helper" "$A" 's|python3 "[^"]*cloud_ci_fetch\.py" "\$url" -o|curl -fsSL "$url" -o|' retries
mutant "helper with one try" 1_cicd/src/scripts/lint/cloud_ci_fetch.py 's/^TRIES, PAUSE = 5, 4/TRIES, PAUSE = 1, 4/' retries
exit $fail
