#!/bin/sh

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/slim-image-flatten.test.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# #2483: the ship's flatten stage carries the wrapped image's config exactly, and an image over its budget fails.
# Executes the two functions of step-build-docker against fixtures and a stubbed docker; each has a mutant.
set -eu
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SCRIPT="$ROOT/1_cicd/src/scripts/cloud-ship-container-step-build-docker.sh"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT INT TERM
pass=0; fail=0
ck() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "  ok   $1"; \
       else fail=$((fail+1)); echo "  FAIL $1 (want '$3', got '$2')"; fi; }
for f in flatten_config_lines render_flatten_dockerfile image_within_budget; do
  awk "/^$f\\(\\) \\{/,/^\\}\$/" "$SCRIPT" >> "$T/fn.sh"
done
. "$T/fn.sh"

cat > "$T/image.json" <<'JSON'
{"linux/amd64":{"architecture":"amd64","config":{"User":"wrong"}},
 "linux/arm64":{"architecture":"arm64","config":{"Env":["PATH=/a:/b","Q=say \"hi\" $HOME"],"Entrypoint":["tini","--"],"Cmd":["run"],
  "WorkingDir":"/app","User":"node","Volumes":{"/opt/data":{}},"ExposedPorts":{"8642/tcp":{}},"Labels":{"a.b":"c"}}}}
JSON
printf 'FROM up AS slim\nRUN true\n# @FLATTEN-FINAL-STAGE@\n' > "$T/Dockerfile"
docker() { case "$1 $2" in "buildx imagetools") cat "$T/image.json" ;; "image inspect") echo "$SIZE" ;; *) return 1 ;; esac; }
render_flatten_dockerfile "$T/Dockerfile" up arm64
F="$T/Dockerfile.flat"
has() { grep -cxF "$1" "$F" || true; }
ck "slim stage kept"           "$(has 'FROM up AS slim')" 1
ck "marker replaced"           "$(grep -c FLATTEN "$F" || true)" 0
ck "one-layer final stage"     "$(has 'COPY --from=slim / /')" 1
ck "env"                       "$(has 'ENV PATH="/a:/b"')" 1
ck "env quotes and dollar"     "$(has 'ENV Q="say \"hi\" \$HOME"')" 1
ck "entrypoint"                "$(has 'ENTRYPOINT ["tini","--"]')" 1
ck "cmd"                       "$(has 'CMD ["run"]')" 1
ck "workdir"                   "$(has 'WORKDIR /app')" 1
ck "user of the built arch"    "$(has 'USER node')" 1
ck "volume"                    "$(has 'VOLUME ["/opt/data"]')" 1
ck "port"                      "$(has 'EXPOSE 8642/tcp')" 1
: > "$T/image.json"
ck "mutant: no registry config fails" "$(render_flatten_dockerfile "$T/Dockerfile" up arm64 >/dev/null 2>&1 && echo built || echo refused)" refused

SIZE=1400000000; ck "within budget passes"  "$(image_within_budget x 1500 >/dev/null && echo ok || echo over)" ok
SIZE=1500000001; ck "mutant: over budget fails" "$(image_within_budget x 1500 >/dev/null && echo ok || echo over)" over
ck "the remote chain checks the budget before it pushes" \
   "$(awk '/\$_REMOTE_BUDGET_CMD$/{b=NR} /docker push \$FULL_IMAGE:\$_ptag && /{p=NR} END{print (b && p && b<p) ? "yes" : "no"}' "$SCRIPT")" yes

echo "slim-image-flatten: $pass ok, $fail failed"
[ "$fail" = 0 ]
