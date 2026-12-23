#!/usr/bin/env bash
# sourced by 9_others/build.sh (tester: 9_others/test/agents-lock.test.sh)
# >>> agents-lock
# Take <repo>/.git/agents.lock (the lock of every git write) of every repo named, for the life of this process. One order for every
# caller (sorted by path), so two multi-repo runs cannot deadlock. A lock this process or an ancestor already holds is not taken again.
_agents_lock_held() {   # <lockfile>  (Linux: fdinfo lists the flocks of a descriptor)
    local p=$$ fd
    while [ "${p:-0}" -gt 1 ]; do
        for fd in /proc/"$p"/fd/*; do
            [ "$fd" -ef "$1" ] || continue   # builtins: a fork per descriptor took seconds on a loaded machine
            grep -q '^lock:.*FLOCK' "/proc/$p/fdinfo/${fd##*/}" 2>/dev/null && return 0
        done
        while read -r pk pv; do [ "$pk" != PPid: ] || { p="$pv"; break; }; done < "/proc/$p/status"
    done
    return 1
}
agents_lock() {   # <repo>...
    local r l fd
    command -v flock >/dev/null 2>&1 || return 0
    while IFS= read -r l; do
        _agents_lock_held "$l" && continue
        exec {fd}>>"$l" || return 1
        flock -w "${LOCK_WAIT:-600}" "$fd" || { echo "agents-lock: $l is still held after ${LOCK_WAIT:-600} s" >&2; return 1; }
    done < <(for r in "$@"; do [ -d "$r/.git" ] && echo "$(cd "$r/.git" && pwd -P)/agents.lock"; done | LC_ALL=C sort -u)
}
# <<< agents-lock
