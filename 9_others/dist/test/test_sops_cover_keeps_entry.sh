#!/usr/bin/env bash

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_sops_cover_keeps_entry.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# sops-cover adds the value to a _credentials entry that has only type and note (#2252: five gitea token
# files) and keeps both; a missing entry is still written whole. Runs the workflow's own step against a
# stand-in sops over temp files; no real secret, no network.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/home" "$T/vault/Linux-Containers/svc/src"
cat > "$T/bin/sops" <<'PY'
#!/usr/bin/env python3
# Fake sops: line 1 "sops: fake", line 2 the base64 JSON document.
import base64, json, sys
a = sys.argv[1:]
def load(f): return json.loads(base64.b64decode(open(f).read().split("\n")[1]))
def path(e): return json.loads(e.replace("][", ","))
if a[0] == "-d":
    d = load(a[3])
    for k in path(a[2]):
        if k not in d: sys.exit(1)
        d = d[k]
    print(d if isinstance(d, str) else json.dumps(d))
else:
    f, keys = a[2], path(a[3]); d = load(f); n = d
    for k in keys[:-1]: n = n.setdefault(k, {})
    n[keys[-1]] = json.loads(sys.stdin.read())
    open(f, "w").write("sops: fake\n" + base64.b64encode(json.dumps(d).encode()).decode() + "\n")
PY
chmod +x "$T/bin/sops"
awk '
  /^      - name: Add the _credentials entry/ { step = 1; next }
  step && /^      - /                         { exit }
  step && /^        run: \|/                  { body = 1; next }
  body                                        { sub(/^          /, ""); print }
' "$ROOT/1_cicd/src/cicd/sops-cover.yml" > "$T/step.sh"
F="$T/vault/Linux-Containers/svc/src/secrets.yaml"
python3 - "$F" <<'PY'
import base64, json, sys
d = {"A": "value-of-a", "B": "value-of-b", "_credentials": {"A": {"type": "token", "note": "old note"}}}
open(sys.argv[1], "w").write("sops: fake\n" + base64.b64encode(json.dumps(d).encode()).decode() + "\n")
PY
for k in A B; do
  env PATH="$T/bin:$PATH" HOME="$T/home" RUNNER_TEMP="$T" SOPS_AGE_KEY=x T_FILE=Linux-Containers/svc/src/secrets.yaml \
    T_KEY="$k" T_TYPE=token T_NOTE="new note" bash -e -c "cd '$T' && . '$T/step.sh'" >/dev/null
done
python3 - "$F" <<'PY'
import base64, json, sys
d = json.loads(base64.b64decode(open(sys.argv[1]).read().split("\n")[1]))
c = d["_credentials"]
assert c["A"] == {"type": "token", "note": "old note", "token": "value-of-a"}, "existing entry lost its note or type: " + str(sorted(c["A"]))
assert c["B"]["token"] == "value-of-b" and c["B"]["note"].startswith("new note"), "missing entry not written whole"
assert d["A"] == "value-of-a" and d["B"] == "value-of-b", "a key changed"
print("ok   sops-cover keeps an existing entry and writes a missing one")
PY
