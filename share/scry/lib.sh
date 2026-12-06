# shellcheck shell=bash
# scry shared library: the handler registry plus helpers that handlers call.
# Sourced by bin/scry before any handler; it sources the platform layer
# (platform/darwin.sh or platform/linux.sh) itself. Must stay compatible
# with bash 3.2 (macOS's /bin/bash): no associative arrays, no mapfile, no
# ${var,,}.

SCRY_H_NAMES=()   # registered handler names
SCRY_H_EXTS=()    # space-separated extensions per handler, lowercase, no dot
SCRY_H_HELP=()    # one-line description per handler, shown by `scry -h`
SCRY_HELPERS=()   # helper binaries reported by `scry --doctor`
SCRY_HELPER_ENABLES=()
SCRY_HELPER_HINTS=()

# Set to 1 by `scry -f`, which then calls a handler's scry_full_NAME. Still
# set for handlers written before that, which chose their variant by it.
FORCE_WINDOW=0
# Set to 1 by `scry --preview`: non-interactive output for previewers like
# fzf. Handlers must not open windows, pagers or players when this is set.
SCRY_PREVIEW=0
# Set to 1 by `scry -A`: skip handlers, show raw bytes through bat --show-all.
SCRY_RAW=0
# Set by `scry -t EXT`: dispatch every file as if it had extension EXT.
SCRY_TYPE=""

# Set to 1 by `scry -e`: handlers with scry_edit_NAME() get to edit the file.
# shellcheck disable=SC2034  # read by bin/scry
SCRY_EDIT=0

# Per-file state. Each file is viewed in its own subshell, so these start
# fresh for every file and scry_cleanup runs when that file's view ends.
# Set by bin/scry for each file, before its handler runs.
SCRY_FILE=""       # the file being viewed, as given; for messages
SCRY_TMP=""        # private temp dir for this file, made by scry_tmp
SCRY_DETACHED=0    # 1 once a window outlives scry (Quick Look, open)
SCRY_PATH=""       # the path the handler gets (./-name, spooled stdin)
SCRY_HANDLER=""    # the handler that claims it, or empty

# Debian and Ubuntu install bat as batcat.
SCRY_BAT=bat
if ! command -v bat >/dev/null 2>&1 && command -v batcat >/dev/null 2>&1; then
    SCRY_BAT=batcat
fi

# scry_register NAME "EXT EXT ..." "HELP"
#   Declare a handler. It must define scry_view_NAME(), which is called
#   with one file path. Optionally it may also define:
#     scry_full_NAME()     used under -f, the heavier, windowed variant;
#                          without it, -f just views
#     scry_preview_NAME()  used under --preview; without it, previews show
#                          a short summary (scry_info)
#     scry_edit_NAME()     used under -e, when there's an easy way to edit
#                          this type; without it, -e just views
#   Extensions may be compound ("tar.gz"). If several handlers claim an
#   extension, the one registered last wins, so user handlers (loaded after
#   the built-in ones) can override them.
scry_register() {
    local name="$1" exts="$2" help="$3" i
    for ((i = 0; i < ${#SCRY_H_NAMES[@]}; i++)); do
        if [ "${SCRY_H_NAMES[$i]}" = "$name" ]; then
            echo "scry: handler '$name' is registered twice; rename one" >&2
            exit 1
        fi
    done
    SCRY_H_NAMES+=("$name")
    SCRY_H_EXTS+=("$exts")
    SCRY_H_HELP+=("$help")
}

# scry_helper BIN "WHAT IT ENABLES" "INSTALL HINT"
#   Declare an external program for `scry --doctor` to check. Repeat
#   declarations of the same BIN are ignored.
scry_helper() {
    local bin="$1" i
    for ((i = 0; i < ${#SCRY_HELPERS[@]}; i++)); do
        [ "${SCRY_HELPERS[$i]}" = "$bin" ] && return 0
    done
    SCRY_HELPERS+=("$bin")
    SCRY_HELPER_ENABLES+=("$2")
    SCRY_HELPER_HINTS+=("$3")
}

# scry_lower STRING -- print STRING lowercased (bash 3.2 has no ${var,,}).
scry_lower() {
    printf '%s' "$1" | tr '[:upper:]' '[:lower:]'
}

# scry_find_handler FILE -- print the name of the handler that claims FILE;
# return 1 if none does.
scry_find_handler() {
    local lower i e
    lower="$(scry_lower "$1")"
    for ((i = ${#SCRY_H_NAMES[@]} - 1; i >= 0; i--)); do
        for e in ${SCRY_H_EXTS[$i]}; do
            case "$lower" in
                *".$e")
                    printf '%s' "${SCRY_H_NAMES[$i]}"
                    return 0
                    ;;
            esac
        done
    done
    return 1
}

# scry_require BIN [HINT] -- exit with an install hint if BIN is missing.
# The hint is HINT if given, else the one BIN was declared with by
# scry_helper, else "$SCRY_INSTALL BIN".
scry_require() {
    local bin="$1" hint="${2:-}" i
    command -v "$bin" >/dev/null 2>&1 && return 0
    if [ -z "$hint" ]; then
        for ((i = 0; i < ${#SCRY_HELPERS[@]}; i++)); do
            [ "${SCRY_HELPERS[$i]}" = "$bin" ] && hint="${SCRY_HELPER_HINTS[$i]}"
        done
    fi
    echo "scry: '$bin' not found. ${hint:-$SCRY_INSTALL $bin}" >&2
    exit 1
}

# Real terminal width, or empty if there's no controlling terminal. Passed
# explicitly to bat/glow since glow's own auto-detection caps at 120
# columns and misreads width when its pager pipes output internally.
# Querying /dev/tty (not `[ -t 1 ]`, which only checks our own stdout)
# gets the controlling terminal's size regardless of where stdout points.
# Inside an fzf preview pane the terminal is wider than the pane, so
# fzf's own $FZF_PREVIEW_COLUMNS wins when it's set.
scry_term_width() {
    local w="${FZF_PREVIEW_COLUMNS:-}"
    if [ -z "$w" ] && [ -e /dev/tty ]; then
        w="$(stty size 2>/dev/null < /dev/tty | awk '{print $2}')"
    fi
    if [ -z "$w" ] && [ -t 1 ]; then
        w="$(tput cols 2>/dev/null)" || w=""
    fi
    [ -n "${SCRY_DEBUG:-}" ] && echo "scry: detected terminal width: ${w:-<none>}" >&2
    printf '%s' "$w"
}

# Run bat at the right width. Honors the global modes: --preview never
# pages, always colors, drops the header box and stops after 500 lines;
# -A adds --show-all.
scry_bat_view() {
    local w args=()
    w="$(scry_term_width)"
    [ -n "$w" ] && args+=(--terminal-width="$w")
    if [ "$SCRY_PREVIEW" = "1" ]; then
        args+=(--paging=never --color=always --style=numbers --line-range=:500)
    else
        args+=(--paging=auto)
    fi
    [ "$SCRY_RAW" = "1" ] && args+=(--show-all)
    "$SCRY_BAT" "${args[@]}" "$@"
}

# What scry does with a file no handler claims (and with piped stdin).
# Under -t, the type doubles as bat's language, so `curl ... | scry -t json`
# is highlighted even though no handler claims json.
scry_fallback() {
    local args=()
    [ "$SCRY_RAW" = "1" ] && scry_require "$SCRY_BAT" "$SCRY_INSTALL bat  (-A needs bat)"
    if command -v "$SCRY_BAT" >/dev/null 2>&1; then
        [ -n "$SCRY_TYPE" ] && args+=(--language="$SCRY_TYPE")
        scry_bat_view ${args[@]+"${args[@]}"} -- "$@"
    else
        cat -- "$@"
    fi
}

# scry_is_remote -- succeed if windows and apps would open on a different
# machine than the one you're looking at. SCRY_REMOTE=1 or 0 says so outright,
# for shells with no ssh variables (a herdr or tmux server you attach to from
# elsewhere); otherwise it's a guess from ssh's variables.
scry_is_remote() {
    case "${SCRY_REMOTE:-}" in
        1) return 0 ;;
        0) return 1 ;;
    esac
    [ -n "${SSH_CONNECTION:-}" ] || [ -n "${SSH_TTY:-}" ] || [ -n "${SSH_CLIENT:-}" ]
}

# scry_edit_text FILE -- edit FILE in $VISUAL, else $EDITOR, else vi.
# The variable may carry arguments ("code -w"), so it's split on purpose.
scry_edit_text() {
    local ed="${VISUAL:-${EDITOR:-vi}}"
    # shellcheck disable=SC2086
    $ed "$1"
}

# scry_tmp -- make sure $SCRY_TMP is a private temp dir for the file being
# viewed. It's removed when that file's view ends (see scry_cleanup), so
# handlers never clean up after themselves.
scry_tmp() {
    [ -n "$SCRY_TMP" ] || SCRY_TMP="$(mktemp -d "${TMPDIR:-/tmp}/scry.XXXXXX")"
}

# scry_stem FILE -- print FILE's name without its directory or extension,
# compound ones included (notes.tar.gz -> notes). For naming what scry makes
# from FILE, so a file-manager window says "notes", not "scry.McJ2WU".
scry_stem() {
    local stem
    stem="$(basename -- "$1")"
    stem="${stem%.*}"
    stem="${stem%.tar}"
    printf '%s' "${stem:-archive}"
}

# Remove this file's temp dir -- unless a detached window may still be
# reading from it. Then it's left for the OS's periodic temp cleanup, since
# deleting it would race the window's open (and usually win).
scry_cleanup() {
    if [ -n "$SCRY_TMP" ] && [ "$SCRY_DETACHED" != "1" ]; then
        rm -rf "$SCRY_TMP"
    fi
}

# scry_each FUNC FILE... -- for a scry_view_many_* whose viewer takes one
# file at a time: FUNC FILE for each, in turn, each as if given alone, so
# one that fails (or exits) doesn't stop the rest. Fails if any failed.
scry_each() {
    local fn="$1" f rc=0
    shift
    for f; do
        set +e
        (
            set -e
            "$fn" "$f"
        )
        # shellcheck disable=SC2181  # `( ... ) || rc=1` would turn off set -e inside
        [ "$?" -eq 0 ] || rc=1
        set -e
    done
    return "$rc"
}

# --- Windows ---
# Everything scry shows outside the terminal (an app, a Quick Look window, a
# video player) goes through the four functions below. Each first checks
# whether a window may open here at all, so no handler has to know about
# ssh, previews or a missing display: where none may, the file's preview is
# shown in the terminal instead. The platform layer does the opening.

# scry_no_window -- print why no window may open here and succeed, or fail
# (printing nothing) if one may.
scry_no_window() {
    if [ "$SCRY_PREVIEW" = "1" ]; then
        echo "this is a preview"
    elif scry_is_remote; then
        echo "this looks like a remote session (SCRY_REMOTE=0 to override)"
    elif ! scry_platform_has_display; then
        echo "there's no graphical session"
    else
        return 1
    fi
}

# scry_preview_file HANDLER FILE -- show FILE the way --preview does: its
# handler's scry_preview_*, else a short summary. HANDLER may be empty.
scry_preview_file() {
    if [ -n "$1" ] && declare -F "scry_preview_$1" >/dev/null; then
        "scry_preview_$1" "$2"
    else
        scry_info "$2"
    fi
}

# scry_need_window [TIP] -- return if a window may open here. Otherwise show
# the file being viewed as its preview, say why (and TIP) on stderr, and end
# this file's view successfully. A preview that asks for a window gets just
# the summary, since its own preview would ask again.
scry_need_window() {
    local why what="$SCRY_FILE"
    why="$(scry_no_window)" || return 0
    if [ "$SCRY_PREVIEW" = "1" ]; then
        scry_info "$SCRY_PATH"
        exit 0
    fi
    [ "$what" != - ] || what=stdin
    echo "scry: no window for '$what': $why. Showing its preview." >&2
    [ -z "${1:-}" ] || echo "scry: $1" >&2
    # From here it's a preview: bat stops paging, and a preview that asks
    # for a window in turn gets the summary rather than asking forever.
    SCRY_PREVIEW=1
    scry_preview_file "$SCRY_HANDLER" "$SCRY_PATH"
    exit 0
}

# scry_open FILE [APP] -- open FILE in its app (on macOS, optionally in
# APP; elsewhere APP is ignored and the default app opens it). The app
# outlives scry, so once it's launched, the file's temp dir is kept.
scry_open() {
    scry_need_window
    scry_platform_open "$@"
    SCRY_DETACHED=1
}

# scry_window FILE -- a quick viewing window for FILE: Quick Look on macOS,
# the default app elsewhere. Like scry_open, it keeps the temp dir.
scry_window() {
    scry_need_window
    scry_platform_window "$1"
    SCRY_DETACHED=1
}

# scry_markdown_window FILE -- FILE's markdown, rendered, in a window.
scry_markdown_window() {
    scry_need_window
    scry_platform_markdown_window "$1"
}

# scry_play_video FILE -- play a video in a player window.
scry_play_video() {
    local tip=""
    command -v mpv >/dev/null 2>&1 \
        && tip="to play it in the terminal: mpv --vo=tct '$SCRY_FILE' (or --vo=kitty)"
    scry_need_window "$tip"
    scry_platform_play_video "$1"
}

# scry_open_extracted DIR -- open DIR, an archive's extracted contents, in
# the file manager. Many archives (GitHub's zips, most tarballs) wrap
# everything in one top-level folder; then open that, not a folder holding
# only it.
scry_open_extracted() {
    local dir="$1" entries
    shopt -s nullglob dotglob
    entries=("$dir"/*)
    shopt -u nullglob dotglob
    if [ "${#entries[@]}" -eq 1 ] && [ -d "${entries[0]}" ]; then
        dir="${entries[0]}"
    fi
    scry_open "$dir"
}

# scry_open_archive FILE EXTRACT -- extract the archive FILE and open its
# contents in the file manager. EXTRACT is a function, called as
# `EXTRACT FILE DIR`, that extracts FILE into the empty folder DIR. DIR is
# named for the archive (so the window says "notes", not "scry.McJ2WU") and
# sits in this file's temp dir, which is kept for the window. macOS's
# __MACOSX clutter is dropped, and a lone top-level folder opens directly.
scry_open_archive() {
    local dest
    scry_need_window
    scry_tmp
    dest="$SCRY_TMP/$(scry_stem "$1")"
    mkdir "$dest"
    "$2" "$1" "$dest"
    rm -rf "$dest/__MACOSX"
    scry_open_extracted "$dest"
}

# Show an image file in the terminal: imgcat in iTerm2, else viu. (Under -f
# it opens a window instead, for user handlers written before scry_full_*.)
scry_show_image() {
    local file="$1"
    if [ "$FORCE_WINDOW" = "1" ]; then
        scry_window "$file"
        return
    fi
    if [ "${TERM_PROGRAM:-}" = "iTerm.app" ] && command -v imgcat >/dev/null 2>&1; then
        imgcat "$file"
    else
        scry_require viu
        # viu asks the terminal whether it speaks the kitty graphics
        # protocol. Ghostty's reply arrives with echo still on, so it's
        # printed over the command line; turn echo off while viu runs.
        local tty=""
        [ ! -t 0 ] || tty="$(stty -g 2>/dev/null)" || tty=""
        [ -z "$tty" ] || stty -echo 2>/dev/null
        viu "$file"
        local rc=$?
        [ -z "$tty" ] || stty "$tty" 2>/dev/null
        return "$rc"
    fi
}

# scry_info FILE -- short summary: name, kind and size. The safe preview
# for anything that can't be rendered as text. The kind comes from file(1),
# which minimal Linux images leave out; then it's just the size.
scry_info() {
    local f="$1" size
    # shellcheck disable=SC2012  # one known path; only ls gives a human size
    size="$(ls -lhd -- "$f" | awk '{print $5}')"
    basename -- "$f"
    if command -v file >/dev/null 2>&1; then
        printf '%s, %s\n' "$(file -b -- "$f")" "$size"
    else
        printf '%s\n' "$size"
    fi
}

# Image for a preview pane: forced block output at the pane width, since
# inline-image protocols (imgcat, kitty) don't work inside fzf.
scry_preview_image_file() {
    local w
    w="$(scry_term_width)"
    scry_require viu
    if [ -n "$w" ]; then
        viu -b -w "$w" "$1"
    else
        viu -b "$1"
    fi
}

# The platform layer: SCRY_PLATFORM=darwin|linux overrides the detection,
# which the test suite uses to run both on any OS. Every non-macOS system
# gets the Linux layer: it's built on freedesktop and portable tools.
if [ -z "${SCRY_PLATFORM:-}" ]; then
    case "$(uname -s)" in
        Darwin) SCRY_PLATFORM=darwin ;;
        *)      SCRY_PLATFORM=linux ;;
    esac
fi
if [ ! -r "$SCRY_SHARE/platform/$SCRY_PLATFORM.sh" ]; then
    echo "scry: no platform layer '$SCRY_PLATFORM' in $SCRY_SHARE/platform" >&2
    exit 1
fi
# shellcheck source=platform/darwin.sh
. "$SCRY_SHARE/platform/$SCRY_PLATFORM.sh"

# bat is the fallback viewer for anything no handler claims, so it belongs
# to the core rather than to any one handler.
scry_helper "$SCRY_BAT" "syntax highlighting, yaml, and the fallback viewer" "$SCRY_INSTALL bat"
scry_helper fzf "scry --fzf (interactive file picker with previews)" "$SCRY_INSTALL fzf"
scry_platform_helpers
