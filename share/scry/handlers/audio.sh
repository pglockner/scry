# shellcheck shell=bash
scry_register audio "mp3 m4a wav wave aiff aif aifc aac flac caf ogg oga opus mka mp2" \
    "plim if installed, else mpv, else $SCRY_AUDIO_FALLBACK_DESC (-f: plim's cover-art window, else mpv's)"
scry_helper plim "audio playback with inline cover art, ogg/opus, cover-art window (-f)" \
    "download it from https://github.com/pglockner/plim/releases"
scry_helper mpv "audio without plim (progress, album-art window with -f, ogg/opus), more video" \
    "$SCRY_INSTALL mpv"

# plim, then mpv: both show progress and take seek/pause keys, and plim
# draws the cover art inline. Without either, the platform's player, which
# is silent.
scry_view_audio() {
    if command -v plim >/dev/null 2>&1; then
        plim -- "$1"
    elif command -v mpv >/dev/null 2>&1; then
        mpv --no-video -- "$1"
    else
        scry_play_audio "$1"
    fi
}

# A window showing the embedded cover art, if any: plim's, else mpv's.
# plim plays in the terminal while its window is open, and closes it when
# done.
scry_full_audio() {
    if command -v plim >/dev/null 2>&1; then
        scry_need_window
        plim --cover=window -- "$1"
        return
    fi
    scry_require mpv
    mpv -- "$1"
}

# Never play sound from a preview; show the file's own metadata instead.
scry_preview_audio() {
    scry_info "$1"
    # mpv lists the file's tags; null outputs and --frames=0 mean nothing
    # plays and it exits right after loading.
    if command -v mpv >/dev/null 2>&1; then
        mpv --ao=null --vo=null --frames=0 --no-audio-display -- "$1" </dev/null 2>/dev/null \
            | grep -v -e '^Exiting' -e '^client removed' || true
        return
    fi
    scry_audio_info "$1"
}
