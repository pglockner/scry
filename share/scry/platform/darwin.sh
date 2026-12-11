# shellcheck shell=bash disable=SC2034  # read by lib.sh, the handlers and bin/scry
# scry platform layer: macOS. Sourced by lib.sh when `uname -s` is Darwin.
# Every platform file defines the same things (see linux.sh for the other):
#
#   SCRY_INSTALL             install-command prefix for hints ("brew install")
#   SCRY_DOCTOR_NOTE         extra line for `scry --doctor`, or empty
#   SCRY_*_DESC              what this platform uses, for `scry -h`
#   SCRY_HINT_GLOW, _VIU, _PLIM  optional: hints for when "SCRY_INSTALL NAME"
#                            can't get them
#   scry_doc_to_text FILE    print an rtf/doc/docx/odt file as plain text
#   scry_pdf_pages FILE      print the page count, or nothing if unknown
#   scry_audio_info FILE     print a few lines about an audio file (may be empty)
#   scry_video_info FILE     the same for a video file
#   scry_play_audio FILE     play audio when neither plim nor mpv is installed
#   scry_platform_helpers    declare this platform's helpers for --doctor
#
# Handlers call these instead of any OS-specific tool. Windows are opened
# for lib.sh's scry_open, scry_window, scry_markdown_window and
# scry_play_video, which first check that one may open here at all:
#
#   scry_platform_has_display        succeed if there's a screen for windows
#   scry_platform_open FILE [APP]    open FILE in its app (or in APP); detached
#   scry_platform_window FILE        a quick viewing window for FILE; detached
#   scry_platform_markdown_window FILE  FILE's markdown, rendered, in a window
#   scry_platform_play_video FILE    play a video
#
# Must stay compatible with bash 3.2.

SCRY_INSTALL="brew install"
SCRY_HINT_PLIM="brew install pglockner/tap/plim"
SCRY_DOCTOR_NOTE="Bundled with macOS (not checked): qlmanage, textutil, tar, afplay, afinfo, mdls, open"
SCRY_WINDOW_DESC="Quick Look window"
SCRY_MARKDOWN_DESC="Quick Look window"
SCRY_FOLDER_DESC="Finder"
SCRY_PDF_DESC="Quick Look window (-f: Preview.app)"
SCRY_VIDEO_DESC="QuickTime Player (mkv, webm, avi: mpv)"
SCRY_AUDIO_FALLBACK_DESC="afplay"
SCRY_DOC_DESC="textutil, as plain text"

# Everything used here ships with macOS; SCRY_DOCTOR_NOTE lists it instead.
scry_platform_helpers() {
    :
}

# A Mac's own session always has its screen; ssh is caught by scry_is_remote.
scry_platform_has_display() {
    :
}

scry_platform_open() {
    local entries
    scry_require open "open ships with macOS; this shouldn't happen"
    if [ -n "${2:-}" ]; then
        open -a "$2" -- "$1"
        return
    fi
    # Finder's column view shows a folder opened this way selected in its
    # parent's column, with its contents out of view. Revealing the first
    # item inside shows the contents in every view. (Hidden files don't
    # count; an empty folder just opens.)
    if [ -d "$1" ]; then
        shopt -s nullglob
        entries=("$1"/*)
        shopt -u nullglob
        if [ "${#entries[@]}" -gt 0 ]; then
            open -R -- "${entries[0]}"
            return
        fi
    fi
    open -- "$1"
}

# A Quick Look window. qlmanage's window doesn't activate itself, since it's
# launched from a background process -- it can open behind the focused
# window. Poll for the process and bring it forward; silently does nothing
# without Accessibility permission granted to the terminal app.
scry_platform_window() {
    scry_require qlmanage "qlmanage ships with macOS; this shouldn't happen"
    qlmanage -p "$1" >/dev/null 2>&1 &
    osascript -e '
        tell application "System Events"
            repeat 20 times
                if exists (first process whose name is "qlmanage") then
                    set frontmost of (first process whose name is "qlmanage") to true
                    exit repeat
                end if
                delay 0.05
            end repeat
        end tell
    ' >/dev/null 2>&1 &
}

# Rendered by the QLMarkdown extension (./install.sh --with quicklook).
scry_platform_markdown_window() {
    scry_window "$1"
}

scry_doc_to_text() {
    scry_require textutil "textutil ships with macOS; this shouldn't happen"
    textutil -convert txt -stdout -- "$1"
}

scry_pdf_pages() {
    local pages
    pages="$(mdls -name kMDItemNumberOfPages -raw -- "$1" 2>/dev/null || true)"
    case "$pages" in ""|"(null)") ;; *) printf '%s\n' "$pages" ;; esac
}

scry_audio_info() {
    afinfo "$1" 2>/dev/null | grep -E 'estimated duration|Data format|sample rate' || true
}

scry_video_info() {
    mdls -name kMDItemDurationSeconds -name kMDItemPixelWidth -name kMDItemPixelHeight \
        -- "$1" 2>/dev/null | grep -v '(null)' || true
}

scry_play_audio() {
    # afplay can't open Ogg or Matroska containers.
    case "$(scry_lower "$1")" in
        *.ogg|*.oga|*.opus|*.mka)
            echo "scry: afplay can't play Ogg or Matroska; install plim: $SCRY_HINT_PLIM" >&2
            exit 1
            ;;
    esac
    scry_require afplay "afplay ships with macOS; this shouldn't happen"
    # afplay doesn't take `--`; scry already made a dash-leading name ./-name.
    afplay "$1"
}

# QuickTime for what it plays, mpv for the rest.
scry_platform_play_video() {
    case "$(scry_lower "$1")" in
        *.mp4|*.mov|*.m4v) scry_open "$1" "QuickTime Player" ;;
        *)
            scry_require mpv "$SCRY_INSTALL mpv (QuickTime can't play this format)"
            mpv -- "$1"
            ;;
    esac
}
