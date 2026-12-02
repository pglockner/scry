# shellcheck shell=bash
scry_register audio "mp3 m4a wav aiff aif aac flac caf ogg oga opus" \
    "mpv, else kew or $SCRY_AUDIO_FALLBACK_DESC (-f: album art via mpv or kew)"
scry_helper mpv "audio playback with progress, album-art window (-f), ogg/opus, more video" \
    "$SCRY_INSTALL mpv"

# Formats kew decodes natively; aiff and caf fall through to the platform player.
scry_kew_supports() {
    case "$(scry_lower "$1")" in
        *.mp3|*.m4a|*.wav|*.aac|*.flac|*.ogg|*.oga|*.opus) return 0 ;;
        *) return 1 ;;
    esac
}

# Prefer mpv when installed: it shows an inline progress line and takes
# seek/pause keys. Without mpv, use kew if installed (--nocover avoids
# grabbing unrelated images from the file's directory; -q exits when done).
# Otherwise the platform's player, which is silent.
scry_view_audio() {
    if command -v mpv >/dev/null 2>&1; then
        mpv --no-video -- "$1"
    elif command -v kew >/dev/null 2>&1 && scry_kew_supports "$1"; then
        kew --nocover -q play "$1"
    else
        scry_play_audio "$1"
    fi
}

# mpv's defaults: a window showing embedded album art, if any. Without mpv,
# fall back to kew with cover art enabled if it's installed.
scry_full_audio() {
    if command -v mpv >/dev/null 2>&1; then
        mpv -- "$1"
    elif command -v kew >/dev/null 2>&1 && scry_kew_supports "$1"; then
        kew -q play "$1"
    else
        scry_require mpv
    fi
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
