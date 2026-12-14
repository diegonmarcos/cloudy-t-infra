#!/bin/sh

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : b_infra/nixhm-sudo-oci-analytics/src/pilot/infra/test-orphan-containerd-purge.sh
# ║   Engine : 1_cicd/src/scripts/cloud-ship-nix-homemanager-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

# test-orphan-containerd-purge.sh (#2113): the system-cleanup purge of an orphaned standalone
# containerd store, run against a temp store with stub dpkg/rpm/systemctl.
#   O1 orphaned (old, no package, service inactive, docker root elsewhere) -> purged
#   O2 written in the last 30 days -> kept
#   O3 docker's managed containerd root IS the store -> kept
#   O4 a distro containerd package installed -> kept
#   O5 containerd.service active -> kept
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
W=$(mktemp -d); fails=0
ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; fails=$((fails + 1)); }
python3 - "$HERE/system-cleanup.nix" "$W/block.sh" <<'PY'
import sys
s = open(sys.argv[1]).read()
a = s.index("    # ── Orphaned standalone containerd store")
b = s.index("    ) || echo \"[system-cleanup] FAILED", a)
t = s[a:b].replace("''${", "${")
open(sys.argv[2], "w").write("\n".join(l[4:] if l.startswith("    ") else l for l in t.split("\n")))
PY
case_run() {  # case_run <label> <expect purged|kept> <toml root> <pkg ii?> <svc active?> <age days>
  rm -rf "$W/store" "$W/bin"; mkdir -p "$W/store/io.containerd.metadata.v1.bolt" "$W/bin" "$W/run"
  echo x > "$W/store/io.containerd.metadata.v1.bolt/meta.db"
  touch -d "$6 days ago" "$W/store/io.containerd.metadata.v1.bolt/meta.db" "$W/store/io.containerd.metadata.v1.bolt" "$W/store"
  printf 'root = "%s"\n' "$3" > "$W/run/containerd.toml"
  printf '#!/bin/sh\n[ "%s" = yes ] && echo "ii  containerd 1.7" || echo "rc  containerd.io 2.1"\n' "$4" > "$W/bin/dpkg"
  printf '#!/bin/sh\nexit 1\n' > "$W/bin/rpm"
  printf '#!/bin/sh\ncase "$*" in *is-active*) [ "%s" = yes ] && exit 0 || exit 3;; esac\nexit 0\n' "$5" > "$W/bin/systemctl"
  chmod +x "$W/bin/"*
  sed -e "s#ORPHAN=/var/lib/containerd#ORPHAN=$W/store#" -e "s#/var/run/docker/containerd/containerd.toml#$W/run/containerd.toml#" "$W/block.sh" > "$W/b.sh"
  out=$(env PATH="$W/bin:$PATH" SUDO="" CLEANUP_PREFIX="[t]" bash "$W/b.sh" 2>&1)
  if [ -d "$W/store" ]; then got=kept; else got=purged; fi
  [ "$got" = "$2" ] && ok "$1 -> $got ($out)" || bad "$1 -> $got, want $2 ($out)"
}
case_run "O1 orphaned store" purged /var/lib/docker/containerd/daemon no no 90
case_run "O2 written 3 days ago" kept /var/lib/docker/containerd/daemon no no 3
case_run "O3 docker's root is the store" kept "$W/store" no no 90
case_run "O4 distro package installed" kept /var/lib/docker/containerd/daemon yes no 90
case_run "O5 containerd.service active" kept /var/lib/docker/containerd/daemon no yes 90
rm -rf "$W"
[ "$fails" = 0 ] && echo "PASS test-orphan-containerd-purge" || { echo "FAILED $fails"; exit 1; }
