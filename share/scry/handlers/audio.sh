# shellcheck shell=bash
scry_register audio "mp3 m4a wav wave aiff aif aifc aac flac caf ogg oga opus mka mp2" \
    "plim if installed, else mpv, else $SCRY_AUDIO_FALLBACK_DESC (-f: plim's cover-art window, else mpv's)"
: "${SCRY_HINT_PLIM:=download it from https://github.com/pglockner/plim/releases, or with Homebrew: brew install pglockner/tap/plim}"
scry_helper plim "audio playback with inline cover art, ogg/opus, cover-art window (-f)" \
    "$SCRY_HINT_PLIM"
scry_helper mpv "audio without plim (progress, album-art window with -f, ogg/opus), more video" \
    "$SCRY_INSTALL mpv"

# plim, then mpv: both show progress and take seek/pause keys, and plim
# draws the cover art inline. Without either, the platform's player, which
# is silent. Neighboring sound files come here together, and play in one
# run of plim or mpv, so one key quits them all; the platform's player
# takes them one at a time.
scry_view_many_audio() {
    if command -v plim >/dev/null 2>&1; then
        plim -- "$@"
    elif command -v mpv >/dev/null 2>&1; then
        mpv --no-video -- "$@"
    else
        scry_each scry_play_audio "$@"
    fi
}

scry_view_audio() {
    scry_view_many_audio "$1"
}

# A window showing the embedded cover art, if any: plim's, else mpv's.
# plim plays in the terminal while its window is open, and closes it when
# done.
scry_full_many_audio() {
    if command -v plim >/dev/null 2>&1; then
        scry_need_window
        plim --cover=window -- "$@"
        return
    fi
    command -v mpv >/dev/null 2>&1 \
        || scry_require plim "$SCRY_HINT_PLIM  (or mpv: $SCRY_INSTALL mpv)"
    mpv -- "$@"
}

scry_full_audio() {
    scry_full_many_audio "$1"
}

# plim's tags-only mode: prints the file's tags, format and duration and
# exits, playing nothing. A plim without it (0.4.0) rejects the option at
# once; then this fails and prints nothing.
scry_plim_info() {
    local info
    command -v plim >/dev/null 2>&1 || return 1
    info="$(plim --info -- "$1" </dev/null 2>/dev/null)" || return 1
    printf '%s\n' "$info"
}

# Never play sound from a preview; show the file's own metadata instead:
# plim's, else mpv's, else the platform's.
scry_preview_audio() {
    scry_info "$1"
    scry_plim_info "$1" && return
    # mpv lists the file's tags; null outputs and --frames=0 mean nothing
    # plays and it exits right after loading.
    if command -v mpv >/dev/null 2>&1; then
        mpv --ao=null --vo=null --frames=0 --no-audio-display -- "$1" </dev/null 2>/dev/null \
            | grep -v -e '^Exiting' -e '^client removed' || true
        return
    fi
    scry_audio_info "$1"
}
