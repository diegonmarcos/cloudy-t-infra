#!/bin/sh

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/scripts/cloud-nix-prebuild-lint.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# cloud-nix-prebuild-lint.sh -- #2208 P1c: the Nix pre-build lint. `nix flake check --no-build` over every VM flake
# (b_infra/nixhm-sudo-*/src), then statix (pinned to the nixpkgs rev the flakes lock) counted per rule against the shrink-only
# baseline 1_cicd/src/scripts/lint/nix-baseline.json by the mirrored coverage guard's findings mode. Run from the repo root by
# nix-lint-check.yml (proving, daily) and by ship.yml's `lint` job (the gate in front of detect). Needs nix with flakes.
set -eu
REV=50ab793786d9de88ee30ec4e4c24fb4236fc2674   # the nixpkgs rev the flakes lock
: > "$RUNNER_TEMP/statix.jsonl"
for d in b_infra/nixhm-sudo-*/src; do
  echo "── $d"
  ( cd "$d" && nix flake check --no-build )
  nix run "github:NixOS/nixpkgs/$REV#statix" -- check "$d" -o json >> "$RUNNER_TEMP/statix.jsonl" || true
done
python3 - "$RUNNER_TEMP/statix.jsonl" "$RUNNER_TEMP/nix-findings.json" <<'PY'
import json, sys
dec = json.JSONDecoder()
txt = open(sys.argv[1]).read(); i = 0; out = []
while i < len(txt):
    while i < len(txt) and txt[i] in " \n\t": i += 1
    if i >= len(txt): break
    obj, j = dec.raw_decode(txt, i); i = j
    for f in (obj if isinstance(obj, list) else [obj]):
        d = "/".join(f["file"].split("/")[:3])
        for r in f.get("report", []):
            for _ in r.get("diagnostics", [None]):
                out.append({"file": d, "code": r.get("name") or "statix-%s" % r.get("code")})
json.dump(out, open(sys.argv[2], "w"))
print("statix findings:", len(out))
PY
python3 1_cicd/src/scripts/lint/cloud-android-lint-coverage-guard.py hadolint --findings "$RUNNER_TEMP/nix-findings.json" --baseline 1_cicd/src/scripts/lint/nix-baseline.json --data 1_cicd/src/scripts/lint/lint-fleet.json
