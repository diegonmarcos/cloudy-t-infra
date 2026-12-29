#!/usr/bin/env bash
# ╔══════════════════════════════════════════════════════════════════╗
# ║ Shared library: inject the GENERATED-FILE banner into an artifact║
# ║                                                                  ║
# ║ Usage (from an engine script):                                   ║
# ║   source "$SRC_DIR/engine/libs/inject-header.sh"                        ║
# ║   inject_header "<src>" "<dest>"            # single file        ║
# ║   inject_header_tree "<src_dir>" "<dest_dir>" # whole tree       ║
# ║                                                                  ║
# ║ Data-driven: reads template + prefix map from                    ║
# ║   9_others/src/generated-header.json                     ║
# ║                                                                  ║
# ║ Behaviour:                                                       ║
# ║   · Shebang-aware — header goes AFTER `#!...` line               ║
# ║   · JSON objects — inject `_generated` meta-key via jq           ║
# ║   · Binary / unknown / skip_extensions — plain cp, no stamp      ║
# ║                                                                  ║
# ║ Env inputs:                                                      ║
# ║   ENGINE_NAME  (rel path to calling engine script)               ║
# ║   REPO_ROOT    (abs path to repo root; banner paths are relative)║
# ╚══════════════════════════════════════════════════════════════════╝

# Guard against double-sourcing.
[ "${_INJECT_HEADER_LIB_LOADED:-}" = "1" ] && return 0
_INJECT_HEADER_LIB_LOADED=1

_ih_tpl_file() {
    local lib_dir
    lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    echo "$lib_dir/generated-header.json"
}

_ih_repo_root() {
    if [ -n "${REPO_ROOT:-}" ]; then
        echo "$REPO_ROOT"
        return
    fi
    cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd
}

# Repo-relative label for {{SOURCE}}. The banner must never carry an absolute
# checkout path: dist/ is committed and compared byte-for-byte against a CI
# render (step_verify_committed_dist), so `/root/git/...` locally vs
# `/home/runner/work/...` in CI is a spurious diff.
#   1. src in ANOTHER git repo than this lib (a container service: a_solutions/
#      is its own cloud-u-containers checkout, nested in CI, standalone
#      locally) → relative to THAT repo's toplevel. Neither REPO_ROOT nor the
#      checkout dir name can then leak in.
#   2. otherwise the historical strip of REPO_ROOT (unchanged, so every banner
#      that was already relative stays byte-identical), retried on physical
#      paths;
#   3. last resort: the bare basename — never an absolute path.
_ih_rel_src() {
    local src="$1" root rel dir top lib_top proot
    dir="$(cd "$(dirname "$src")" 2>/dev/null && pwd -P)" || dir=""
    if [ -n "$dir" ]; then
        top="$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null)" || top=""
        [ -n "$top" ] && top="$(cd "$top" && pwd -P)"
        lib_top="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel 2>/dev/null)" || lib_top=""
        [ -n "$lib_top" ] && lib_top="$(cd "$lib_top" && pwd -P)"
        if [ -n "$top" ] && [ "$top" != "$lib_top" ]; then
            if [ "$dir" = "$top" ]; then echo "${src##*/}"; else echo "${dir#$top/}/${src##*/}"; fi
            return
        fi
    fi
    root="$(_ih_repo_root)"
    rel="${src#$root/}"
    case "$rel" in /*) ;; *) echo "$rel"; return ;; esac
    if [ -n "$dir" ]; then
        proot="$(cd "$root" 2>/dev/null && pwd -P)" || proot=""
        if [ -n "$proot" ] && [ "$dir" != "$proot" ]; then
            rel="${dir#$proot/}/${src##*/}"
            case "$rel" in /*) ;; *) echo "$rel"; return ;; esac
        fi
    fi
    echo "${src##*/}"
}

_ih_engine() {
    echo "${ENGINE_NAME:-1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh}"
}

# Emit the comment prefix for a file, or empty string if unknown.
_ih_prefix_for() {
    local path="$1"
    local tpl
    tpl="$(_ih_tpl_file)"
    local base="${path##*/}"
    local ext="${base##*.}"

    # basename match wins (hooks with no extension, gitignore/gitmodules/gitconfig)
    local by_base
    by_base=$(jq -r --arg n "$base" '.comment_by_basename[$n] // empty' "$tpl" 2>/dev/null)
    [ -n "$by_base" ] && { echo "$by_base"; return; }

    # extension match (if ext != base, i.e. file actually has an extension)
    if [ "$ext" != "$base" ]; then
        local by_ext
        by_ext=$(jq -r --arg e "$ext" '.comment_by_ext[$e] // empty' "$tpl" 2>/dev/null)
        [ -n "$by_ext" ] && { echo "$by_ext"; return; }
    fi

    echo ""
}

# Is this file a skip_extension (binary, vendored, etc.) or skip_basename
# (auto-managed metadata: lockfiles, terraform state, etc.)?
_ih_should_skip() {
    local path="$1"
    local tpl
    tpl="$(_ih_tpl_file)"
    local base="${path##*/}"
    # Exact basename match (lockfiles, terraform state)
    if jq -er --arg b "$base" '(.skip_basenames // [])[] | select(. == $b)' "$tpl" >/dev/null 2>&1; then
        return 0
    fi
    # Extension suffix match (binaries, vendored minified)
    jq -er --arg b "$base" '.skip_extensions[] | select(. as $e | $b | endswith("." + $e))' "$tpl" >/dev/null 2>&1
}

# Does this look like JSON?
_ih_is_json() {
    local path="$1"
    case "${path##*.}" in
        json) return 0 ;;
        *)    return 1 ;;
    esac
}

# Render the banner lines (no comment prefix yet) with placeholders filled.
_ih_render_banner() {
    local rel_src="$1"
    local engine="$2"
    local tpl
    tpl="$(_ih_tpl_file)"
    local rebuild
    rebuild=$(jq -r '.rebuild_cmd' "$tpl")

    jq -r '.template[]' "$tpl" \
        | sed "s|{{SOURCE}}|$rel_src|g" \
        | sed "s|{{ENGINE}}|$engine|g" \
        | sed "s|{{REBUILD_CMD}}|$rebuild|g"
}

# Build the full header block (prefixed) for a given comment char.
_ih_build_header() {
    local prefix="$1"
    local rel_src="$2"
    local engine="$3"

    # CSS and LESS have no line comment (`//` breaks postcss): "/*" means one block comment around the banner.
    local open="" close=""
    if [ "$prefix" = "/*" ]; then open="/*"; close="*/"; prefix=""; fi
    [ -z "$open" ] || printf '%s\n' "$open"
    _ih_render_banner "$rel_src" "$engine" | while IFS= read -r line; do
        printf '%s %s\n' "$prefix" "$line"
    done
    [ -z "$close" ] || printf '%s\n' "$close"
}

# Is this JSON basename opted out of stamping? (schema-strict formats, or
# files whose `description` is semantically consumed downstream — npm's
# package.json publishes it, tsc rejects unknown root keys.)
_ih_json_skipped() {
    local base="${1##*/}"
    jq -er --arg b "$base" '(.json_skip_basenames // [])[] | select(. == $b)' \
        "$(_ih_tpl_file)" >/dev/null 2>&1
}

# JSON injection: hoist a `_generated` meta-key to the top of the root object
# AND fold a human-readable notice into `description`. JSON carries no
# comments, so these two together are the only way a generated JSON can say
# what it is, where its source of truth lives, and which engine rebuilds it.
# Fails loudly if root is not an object — that schema is not supported.
_ih_inject_json() {
    local src="$1"
    local dest="$2"
    local rel_src="$3"
    local engine="$4"
    local tpl
    tpl="$(_ih_tpl_file)"
    local rebuild notice want_desc
    rebuild=$(jq -r '.rebuild_cmd' "$tpl")
    want_desc=$(jq -r '.json_description_notice // true' "$tpl")
    notice=$(jq -r '.json_notice_template // "GENERATED — DO NOT EDIT · SoT: {{SOURCE}} · Engine: {{ENGINE}} · Rebuild: {{REBUILD_CMD}}"' "$tpl" \
        | sed -e "s|{{SOURCE}}|$rel_src|g" -e "s|{{ENGINE}}|$engine|g" -e "s|{{REBUILD_CMD}}|$rebuild|g")

    if ! jq -e 'type == "object"' "$src" >/dev/null 2>&1; then
        echo "ERROR: inject_header: JSON root must be an object (got array/scalar): $src" >&2
        return 1
    fi

    mkdir -p "$(dirname "$dest")"
    # `description` is PREPENDED to, never replaced — a generated file may
    # still carry a real description that downstream registries render.
    jq \
        --arg src "$rel_src" \
        --arg engine "$engine" \
        --arg rebuild "$rebuild" \
        --arg notice "$notice" \
        --argjson want_desc "$([ "$want_desc" = "false" ] && echo false || echo true)" \
        '. = ({
            _generated: {
                warning: "DO NOT EDIT — generated file, not a source of truth",
                source:  $src,
                engine:  $engine,
                rebuild: $rebuild
            }
        } + .)
        | if $want_desc then
              .description =
                  (if (.description // "") == "" then $notice
                   elif (.description | tostring | startswith("⚠ GENERATED")) then (.description | tostring)
                   else $notice + " — " + (.description | tostring) end)
          else . end' \
        "$src" > "$dest"
}

# Converge `dest` on the mode its consumers need.
#
# The rule is derived from the artifact, never from a per-file list: a file
# whose first two bytes are `#!` declares itself runnable, and a src file that
# is already executable stays executable. Both clauses matter — 7 src scripts
# carry a shebang while sitting at 644, and the extensionless git hooks carry
# no extension to key a table off.
#
# Applied on EVERY copy path, because three of the four did not set a mode at
# all: `cp` is umask-dependent and the jq JSON path creates a fresh 0644 file.
# The exec bit used to arrive instead as a side effect of build.sh's DEPLOY
# phase, whose `chmod +x "$SCRIPTS_TARGET"/*.sh` reached back into dist through
# the .github/workflows/scripts symlink. `build` alone therefore left 34
# artifacts at 644 and reported every one of them as modified.
#
# Both branches are set, not just the +x one, so a dist file left behind by an
# earlier run converges instead of keeping a mode its source no longer claims.
_ih_apply_mode() {
    local src="$1"
    local dest="$2"
    if [ -x "$src" ] || [ "$(head -c2 "$dest" 2>/dev/null)" = '#!' ]; then
        chmod +x "$dest"
    else
        chmod -x "$dest"
    fi
}

# Public: inject header when copying `src` → `dest`.
inject_header() {
    _ih_copy_one "$1" "$2" || return $?
    _ih_apply_mode "$1" "$2"
}

_ih_copy_one() {
    local src="$1"
    local dest="$2"
    local repo_root engine rel_src prefix first_line
    repo_root="$(_ih_repo_root)"
    engine="$(_ih_engine)"
    rel_src="$(_ih_rel_src "$src")"

    mkdir -p "$(dirname "$dest")"

    # 1. Binary / skip → plain copy.
    if _ih_should_skip "$src"; then
        cp "$src" "$dest"
        return 0
    fi

    # 2. JSON → stamped BY DEFAULT (`_generated` meta-key + `description`
    #    notice). An unstamped generated file gets hand-edited and silently
    #    reverted on the next build — the exact failure this engine prevents.
    #    Opt out per-file via `json_skip_basenames` in generated-header.json
    #    (schema-strict formats), or per-run via INJECT_JSON=0.
    if _ih_is_json "$src"; then
        if [ "${INJECT_JSON:-1}" = "0" ] || _ih_json_skipped "$src"; then
            cp "$src" "$dest"
            return 0
        fi
        # Non-object roots (arrays) can't hold a meta-key — copy, don't fail
        # the whole build over a shape the stamp doesn't fit.
        if ! jq -e 'type == "object"' "$src" >/dev/null 2>&1; then
            cp "$src" "$dest"
            return 0
        fi
        _ih_inject_json "$src" "$dest" "$rel_src" "$engine"
        return $?
    fi

    # 3. Text with known comment prefix → banner injection.
    prefix="$(_ih_prefix_for "$src")"
    if [ -z "$prefix" ]; then
        # Unknown file type — plain cp (don't corrupt unfamiliar formats).
        cp "$src" "$dest"
        return 0
    fi

    first_line="$(head -n1 "$src" 2>/dev/null || true)"

    local header
    header="$(_ih_build_header "$prefix" "$rel_src" "$engine")"

    if [ "${first_line:0:2}" = "#!" ]; then
        # Preserve shebang on line 1.
        {
            printf '%s\n\n' "$first_line"
            printf '%s\n\n' "$header"
            tail -n +2 "$src"
        } > "$dest"
    else
        {
            printf '%s\n\n' "$header"
            cat "$src"
        } > "$dest"
    fi
}

# Public: stamp an already-existing file in place.
#
# Use case: engine steps that emit artifacts via `cat > $DIST_DIR/foo <<EOF`
# (e.g. cloud-ship-container-step-build-docker.sh emits Dockerfile.native).
# There is no src/ counterpart to inject from — the file is generated content.
# This helper rewrites the file with the GENERATED-FILE banner prepended,
# using the same prefix/shebang/skip rules as inject_header().
#
# Args:
#   $1 = path to the file to stamp (will be rewritten in place)
#   $2 = optional virtual source label for the {{SOURCE}} placeholder
#        (defaults to the file path, relative to repo root)
stamp_header_inplace() {
    local target="$1"
    local virtual_src="${2:-$target}"
    local repo_root engine rel_src prefix first_line tmp header
    [ -f "$target" ] || return 0
    repo_root="$(_ih_repo_root)"
    engine="$(_ih_engine)"
    case "$virtual_src" in
        /*) rel_src="$(_ih_rel_src "$virtual_src")" ;;
        *)  rel_src="$virtual_src" ;;
    esac

    # Skip rules apply to in-place stamping too.
    if _ih_should_skip "$target"; then
        return 0
    fi

    # JSON: only stamp when explicitly opted in (matches inject_header).
    if _ih_is_json "$target"; then
        if [ "${INJECT_JSON:-0}" = "1" ]; then
            tmp="$(mktemp)"
            _ih_inject_json "$target" "$tmp" "$rel_src" "$engine" || { rm -f "$tmp"; return 1; }
            mv "$tmp" "$target"
        fi
        return 0
    fi

    prefix="$(_ih_prefix_for "$target")"
    [ -z "$prefix" ] && return 0   # unknown type — leave untouched

    # Idempotent: skip if already stamped.
    local marker
    marker=$(jq -r '.marker' "$(_ih_tpl_file)")
    if head -n 20 "$target" | grep -qF "$marker"; then
        return 0
    fi

    first_line="$(head -n1 "$target" 2>/dev/null || true)"
    header="$(_ih_build_header "$prefix" "$rel_src" "$engine")"
    tmp="$(mktemp)"
    if [ "${first_line:0:2}" = "#!" ]; then
        {
            printf '%s\n\n' "$first_line"
            printf '%s\n\n' "$header"
            tail -n +2 "$target"
        } > "$tmp"
    else
        {
            printf '%s\n\n' "$header"
            cat "$target"
        } > "$tmp"
    fi
    if [ -x "$target" ]; then chmod +x "$tmp"; fi
    mv "$tmp" "$target"
}

# Public: recursively walk src_dir and inject header into every file,
# mirroring the tree under dest_dir.
inject_header_tree() {
    local src_dir="$1"
    local dest_dir="$2"
    [ -d "$src_dir" ] || return 0
    local f rel dest
    # `find -L` dereferences symlinks, matching `cp -rL` semantics the
    # engines used previously (symlinks-to-files are copied as real files).
    while IFS= read -r -d '' f; do
        rel="${f#$src_dir/}"
        dest="$dest_dir/$rel"
        inject_header "$f" "$dest"
    done < <(find -L "$src_dir" -type f -print0)
}

# ── CLI entry point ────────────────────────────────────────────────────
# Allows POSIX-sh engines to call the lib as a subprocess:
#   /path/to/inject-header.sh file <src> <dest>
#   /path/to/inject-header.sh tree <src_dir> <dest_dir>
# Sourced usage still works — this block only runs when executed directly.
if [ "${BASH_SOURCE[0]:-$0}" = "${0}" ]; then
    case "${1:-}" in
        file)
            [ $# -eq 3 ] || { echo "usage: $0 file <src> <dest>" >&2; exit 2; }
            inject_header "$2" "$3"
            ;;
        tree)
            [ $# -eq 3 ] || { echo "usage: $0 tree <src_dir> <dest_dir>" >&2; exit 2; }
            inject_header_tree "$2" "$3"
            ;;
        stamp)
            # In-place stamp for engine-generated artifacts (heredoc/cat>file
            # output that has no src/ counterpart, e.g. Dockerfile.native).
            [ $# -ge 2 ] && [ $# -le 3 ] || { echo "usage: $0 stamp <file> [virtual_src]" >&2; exit 2; }
            stamp_header_inplace "$2" "${3:-}"
            ;;
        *)
            echo "usage: $0 {file|tree|stamp} ..." >&2
            exit 2
            ;;
    esac
fi
