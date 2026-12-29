#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_decl_derive.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2468 decl-derive.yml derives exactly as ship-gen-configs.yml does (same steps, in order) and commits, pushes and dispatches nothing.
# `--selftest` proves each rule red on a planted mutation. Run: bash 9_others/test/test_decl_derive.sh [--selftest]
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
check() { # decl-derive.yml ship-gen-configs.yml
  python3 - "$1" "$2" <<'PY'
import re, sys, yaml
d, g = (yaml.safe_load(open(p)) for p in sys.argv[1:3])
bad = []
want = g["jobs"]["generate"]["steps"]
want = want[:[s.get("name") for s in want].index("Commit regenerated dist")]
have = d["jobs"]["derive"]["steps"]
norm = lambda s: str(s).replace("client_payload.after", "client_payload.sha")
if [norm(s) for s in want] != [norm(s) for s in have[:-1]]:
    bad.append("the steps are not ship-gen-configs' up to its commit")
if "upload-artifact" not in have[-1].get("uses", "") or "build-caddy" not in have[-1]["with"]["path"]:
    bad.append("the derived caddy documents are not uploaded")
if re.search(r"git (-\S+ \S+ )*(commit|push)\b|gh-pages|/dispatches|workflow run", "\n".join(str(s.get("run", "")) for s in have)):
    bad.append("a step commits, pushes or dispatches")
if d["jobs"]["derive"]["permissions"].get("contents") != "read" or d["permissions"].get("contents") != "read":
    bad.append("it can write the repository")
on = d.get("on", d.get(True))
if list(on) != ["repository_dispatch"] or on["repository_dispatch"]["types"] != ["decl-derive"]:
    bad.append("it runs on more than its own dispatch")
for b in bad:
    print("FAIL:", b)
sys.exit(1 if bad else 0)
PY
}
A="$ROOT/1_cicd/src/cicd/decl-derive.yml"; B="$ROOT/1_cicd/src/cicd/ship-gen-configs.yml"
if [ "${1:-}" = "--selftest" ]; then
  t=$(mktemp -d); bad=0
  for m in 's/contents: read/contents: write/' 's/types: \[decl-derive\]/types: [containers-push]/' 's/cloud-builder gen-configs/cloud-builder other/' 's/name: decl-derive$/name: x/;s/build-caddy\*\.json/other.json/' '$a\      - run: git push origin HEAD:main'; do
    sed "$m" "$A" > "$t/d.yml"
    if check "$t/d.yml" "$B" >/dev/null 2>&1; then echo "SURVIVED: $m"; bad=1; fi
  done
  rm -rf "$t"; [ $bad = 0 ] && echo "selftest: every mutation turned the test red"; exit $bad
fi
check "$A" "$B" && echo "ok: decl-derive derives as gen-configs does and writes nothing"
