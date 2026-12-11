#!/usr/bin/env bash
# scry's test suite. Every helper (glow, viu, qlmanage, open, ...) is a stub
# that logs its arguments, so the tests check dispatch -- which viewer gets
# called, with what -- and run anywhere, without any helper installed.
# SCRY_PLATFORM picks the platform layer, so both the macOS and the Linux
# one are tested on either OS.
#
#   make test                        # with the bash on PATH
#   SCRY_BASH=/bin/bash make test    # e.g. macOS's bash 3.2
# Stub bodies and handler fixtures are shell code, single-quoted on purpose.
# shellcheck disable=SC2016
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
ROOT="$PWD"
BASH_UNDER_TEST="$(command -v "${SCRY_BASH:-bash}")" || exit 1

WORK="$(mktemp -d "${TMPDIR:-/tmp}/scry-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
STUBS="$WORK/stubs" LOG="$WORK/log" T="$WORK/tmp" F="$WORK/files"
mkdir -p "$STUBS" "$T" "$F"

# stub NAME [BODY] -- a fake helper that logs "NAME ARGS..." and runs BODY.
stub() {
    printf '#!/bin/sh\necho "%s $*" >> "%s"\n%s\n' "$1" "$LOG" "${2:-}" > "$STUBS/$1"
    chmod +x "$STUBS/$1"
}
for b in viu vd mpv qlmanage osascript open textutil afplay mdls fzf imgcat \
    xdg-open pandoc antiword ffplay apt-get myed; do
    stub "$b"
done
stub pdfinfo 'echo "Pages:          3"'
stub ffprobe 'echo codec_name=h264'
# bat and glow print what they were given, whether a path or - (stdin):
# scry passes glow the file on stdin unless stdin is a terminal.
PRINT_INPUT='for a; do case "$a" in -) cat ;; -*) ;; *) [ ! -f "$a" ] || cat -- "$a" ;; esac; done'
stub glow "$PRINT_INPUT"
stub bat "$PRINT_INPUT"
# f3d "renders" by writing a non-empty --output file.
stub f3d 'for a; do case "$a" in --output=*) echo png > "${a#--output=}" ;; esac; done'

# The system tools scry itself uses, and nothing else, so no real helper
# installed on this machine can leak into a test.
SYSBIN="$WORK/sysbin"
mkdir -p "$SYSBIN"
for b in awk basename cat column cut dirname file grep head ls mkdir mktemp pwd readlink sleep \
    rm sort stty tar touch tput tr uname unzip find env sh wc; do
    p="$(command -v "$b")" && ln -s "$p" "$SYSBIN/$b"
done

pass=0 fail=0
ok()  { pass=$((pass + 1)); }
bad() {
    fail=$((fail + 1))
    printf 'FAIL [%s]: %s\n' "${PLATFORM:-auto}" "$1"
    [ -z "${2:-}" ] || printf '%s\n' "$2" | sed 's/^/    /'
}

# run ARGS... -- run scry with the stubs; sets $out (stdout+stderr), $rc.
# $PLATFORM is the platform layer to use (empty: detect it); $DISP is
# $DISPLAY (empty: no graphical session). Run from a terminal, scry would
# measure it; FZF_PREVIEW_COLUMNS takes precedence, so it pins the width
# and the tests pass anywhere.
PLATFORM=darwin DISP=""
run() {
    : > "$LOG"
    out="$(cd "$F" && env -i PATH="$STUBS:$SYSBIN" HOME="$WORK" TMPDIR="$T" EDITOR=myed FZF_PREVIEW_COLUMNS=80 SSH_CONNECTION="${SSH:-}" SCRY_REMOTE="${REMOTE:-}" \
        SCRY_PLATFORM="$PLATFORM" DISPLAY="$DISP" SCRY_USER_HANDLERS="$WORK/handlers" \
        "$BASH_UNDER_TEST" "$ROOT/bin/scry" "$@" 2>&1 < "${STDIN:-/dev/null}")"
    rc=$?
}
expect_rc()     { if [ "$rc" -eq "$1" ]; then ok; else bad "$2: exit $rc, want $1" "$out"; fi; }
expect_out()    { case "$out" in *"$1"*) ok ;; *) bad "$2: output lacks '$1'" "$out" ;; esac; }
# Retries for a moment: Quick Look is launched in the background.
expect_called() {
    local tries=10
    while [ "$tries" -gt 0 ]; do
        if grep -qF -- "$1" "$LOG"; then ok; return; fi
        sleep 0.1
        tries=$((tries - 1))
    done
    bad "$2: no call '$1'" "$(cat "$LOG")"
}
expect_silent() { if grep -q "^$1 " "$LOG"; then bad "$2: $1 was called" "$(cat "$LOG")"; else ok; fi; }
expect_no_call() { if grep -qF -- "$1" "$LOG"; then bad "$2: called '$1'" "$(cat "$LOG")"; else ok; fi; }
# expect_seq "NAME..." DESC -- the stubs called, in order, are exactly NAME...
expect_seq() {
    local got
    got="$(cut -d' ' -f1 "$LOG" | tr '\n' ' ')"
    if [ "$got" = "$1 " ]; then ok; else bad "$2: called '$got', want '$1'" "$(cat "$LOG")"; fi
}
# expect_tmp N DESC -- N temp dirs are left behind in $TMPDIR.
expect_tmp() {
    local n
    n="$(find "$T" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')"
    if [ "$n" = "$1" ]; then ok; else bad "$2: $n temp dirs, want $1" "$(ls -la "$T")"; fi
}

printf '# hi\n' > "$F/notes.md"
printf '# hi\n' > "$F/LOUD.MD"
printf 'a,b\n' > "$F/-dash.csv"
printf 'a,b\n1,2\n' > "$F/t.csv"
printf 'solid x\n' > "$F/part.stl"
printf 'plain text\n' > "$F/plain.txt"
printf '%%PDF-1.4\n' > "$F/doc.pdf"
printf '<p>page</p>\n' > "$F/page.html"
: > "$F/report.docx"
: > "$F/old.doc"
: > "$F/song.ogg"
: > "$F/song.wav"
: > "$F/song.mka"
: > "$F/-loud.wav"
: > "$F/clip.mkv"
: > "$F/clip.mp4"
(cd "$F" && tar -cf a.tar.gz plain.txt)

# ===== macOS platform layer, and everything platform-independent =====

# --- dispatch ---
run notes.md;           expect_called "glow -p -w 80 -" "md -> glow"; expect_out "# hi" "md -> glow gets the file"
run LOUD.MD;            expect_called "glow" "extensions are case-insensitive"
run t.csv;              expect_called "vd t.csv" "csv -> visidata"
run plain.txt;          expect_out "plain text" "unclaimed -> bat"
run a.tar.gz;           expect_out "plain.txt" "tar.gz -> listing"
run song.ogg;           expect_called "mpv --no-video -- song.ogg" "audio -> mpv"
run -f song.ogg;        expect_called "mpv -- song.ogg" "audio -f -> mpv window"
run clip.mkv;           expect_called "mpv -- clip.mkv" "mkv -> mpv"
run clip.mp4;           expect_called "open -a QuickTime Player -- clip.mp4" "mp4 -> QuickTime"
run doc.pdf;            expect_called "qlmanage -p doc.pdf" "pdf -> Quick Look"
run -f doc.pdf;         expect_called "open -a Preview -- doc.pdf" "pdf -f -> Preview"
run page.html;          expect_out "<p>page</p>" "html -> source in the terminal"; expect_silent open "html opens nothing without -f"
run -f page.html;       expect_called "open -- page.html" "html -f -> default browser"
run -p page.html;       expect_silent open "html preview opens nothing"
run -e page.html;       expect_called "myed page.html" "-e html -> editor"
run .;                  expect_out "notes.md" "dir -> ls"

# --- audio: plim, else mpv, else afplay ---
PLIM_INFO='case "$1" in --info) echo "Title: Silence" ;; esac'
PLIM_NO_INFO='case "$1" in --info) echo "error: unexpected argument --info" >&2; exit 2 ;; esac'
stub plim "$PLIM_INFO"
run song.ogg;           expect_called "plim -- song.ogg" "audio -> plim"; expect_silent mpv "plim comes before mpv"
run -f song.ogg;        expect_called "plim --cover=window -- song.ogg" "audio -f -> plim's cover window"
SSH="1.2.3.4 5 6.7.8.9 22" run -f song.ogg
expect_no_call "--cover=window" "-f audio over ssh opens no cover window"; expect_called "plim -- song.ogg" "and plays in the terminal"
run -p song.ogg;        expect_out "Title: Silence" "audio preview shows plim's info"
expect_no_call "plim -- " "and plays nothing"; expect_silent mpv "and doesn't ask mpv"
run --doctor;           expect_out "ok       plim" "doctor checks plim"
# Neighboring sound files play in one player run.
run song.ogg song.wav song.mka
expect_called "plim -- song.ogg song.wav song.mka" "three sound files -> one plim run"; expect_seq "plim" "and no other"
run song.ogg plain.txt song.wav song.mka
expect_seq "plim bat plim" "sound, text, sound, sound -> plim, bat, plim"
expect_called "plim -- song.ogg" "the first on its own"; expect_called "plim -- song.wav song.mka" "the last two together"
run song.ogg gone.mp3 song.wav
expect_rc 1 "a missing file among sound files fails the run"; expect_out "gone.mp3: No such file" "and says so"
expect_seq "plim plim" "and the files around it still play"
run -f song.ogg song.wav; expect_called "plim --cover=window -- song.ogg song.wav" "-f: one cover window for the group"
run -p song.ogg song.wav; expect_no_call "song.ogg song.wav" "previews never group"
run -e song.ogg song.wav; expect_seq "plim plim" "-e never groups"
stub fzf 'cat > /dev/null; printf "./song.ogg\n./song.wav\n"'
run --fzf;              expect_called "plim -- ./song.ogg ./song.wav" "sound files picked in fzf -> one plim run"
stub fzf
stub plim 'exit 3'
run song.ogg song.wav;  expect_rc 1 "a grouped player that fails fails the run"
stub plim "$PLIM_NO_INFO"   # plim 0.4.0 has no --info
run -p song.ogg;        expect_called "mpv --ao=null" "a plim without --info: preview asks mpv"
case "$out" in *unexpected*) bad "and plim's error isn't shown" "$out" ;; *) ok ;; esac
rm "$STUBS/mpv"; stub afinfo 'echo "estimated duration: 1.000000 sec"'
run -p song.ogg;        expect_out "estimated duration" "a plim without --info and no mpv: preview asks afinfo"
run song.ogg
expect_rc 0 "plim without mpv plays ogg"; expect_called "plim -- song.ogg" "ogg -> plim, not afplay"
run -f song.ogg;        expect_called "plim --cover=window -- song.ogg" "-f needs no mpv with plim"
rm "$STUBS/plim"
run song.wav;           expect_called "afplay song.wav" "audio without plim or mpv -> afplay"
run song.wav -- -loud.wav
expect_seq "afplay afplay" "afplay takes sound files one at a time"; expect_called "afplay ./-loud.wav" "dash-leading names as paths"
run song.ogg song.mka
expect_rc 1 "afplay can't play ogg or mka"; expect_silent afplay "and isn't tried"
expect_out "afplay can't play Ogg or Matroska; install plim: brew install pglockner/tap/plim" "and scry says what plays them"
run -f song.ogg;        expect_out "'plim' not found. brew install pglockner/tap/plim  (or mpv: brew install mpv)" "-f audio without plim or mpv suggests plim"
run --doctor;           expect_out "install: brew install pglockner/tap/plim" "doctor says where plim comes from"
stub mpv; rm "$STUBS/afinfo"
run song.ogg song.wav;  expect_called "mpv --no-video -- song.ogg song.wav" "without plim, sound files group into mpv"

# --- options ---
run notes.md -f;        expect_called "qlmanage -p notes.md" "option after the file"
run -fA plain.txt;      expect_called "bat --terminal-width=80 --paging=auto --show-all -- plain.txt" "bundled -fA"
run -p -f notes.md;     expect_silent qlmanage "--preview overrides -f"
run -F notes.md;        expect_called "qlmanage -p notes.md" "-F is -f"
run -a plain.txt;       expect_called "--show-all" "-a is -A"
run -fa plain.txt;      expect_called "--show-all" "bundled -fa"
run -P notes.md;        expect_called "glow -s dark" "-P is -p"
run -T md plain.txt;    expect_called "glow" "-T is -t"
run -Tmd plain.txt;     expect_called "glow" "-Tmd attached value"
run -H;                 expect_out "model3d" "-H is -h"

# --- -f over ssh falls back to the terminal view ---
SSH="1.2.3.4 5 6.7.8.9 22" run -f notes.md
expect_silent qlmanage "-f over ssh opens no window"; expect_called "glow -p" "-f over ssh views in the terminal"
expect_out "-f ignored" "-f over ssh says so"
SSH="1.2.3.4 5 6.7.8.9 22" REMOTE=0 run -f notes.md; expect_called "qlmanage -p notes.md" "SCRY_REMOTE=0 allows windows over ssh"
REMOTE=1 run -f notes.md;  expect_silent qlmanage "SCRY_REMOTE=1 marks a shell with no ssh variables remote"
SSH="1.2.3.4 5 6.7.8.9 22" run notes.md;             expect_silent qlmanage "ssh without -f is untouched"
# A file whose normal view is a window shows its preview instead.
SSH="1.2.3.4 5 6.7.8.9 22" run doc.pdf
expect_rc 0 "pdf over ssh succeeds"; expect_silent qlmanage "pdf over ssh opens no Quick Look"
expect_out "no window for 'doc.pdf': this looks like a remote session" "pdf over ssh says why"
expect_out "doc.pdf" "pdf over ssh shows its summary"
SSH="1.2.3.4 5 6.7.8.9 22" run -f doc.pdf
expect_silent qlmanage "-f pdf over ssh opens no Quick Look"; expect_silent open "-f pdf over ssh opens no Preview"
SSH="1.2.3.4 5 6.7.8.9 22" run clip.mp4;             expect_silent open "mp4 over ssh opens no QuickTime"
SSH="1.2.3.4 5 6.7.8.9 22" run -e report.docx
expect_silent open "-e docx over ssh opens no app"; expect_called "textutil" "-e docx over ssh shows the text"

# --- -e: edit where it's easy, else view ---
run -e notes.md;        expect_called "myed notes.md" "-e markdown -> editor"
run -E plain.txt;       expect_called "myed plain.txt" "-E unclaimed -> editor"
run -e t.csv;           expect_called "vd t.csv" "-e csv -> visidata"
run -e report.docx;     expect_called "open -- report.docx" "-e docx -> default app"
run -e doc.pdf;         expect_called "qlmanage -p doc.pdf" "-e without an editor views"
run -e song.ogg;        expect_silent myed "-e audio is not edited"
run -pe notes.md;       expect_silent myed "--preview overrides -e"
STDIN="$F/plain.txt" run -e; expect_silent myed "-e leaves stdin alone"
run -- -dash.csv;       expect_called "vd ./-dash.csv" "dash-leading name becomes ./-name"
run -z;                 expect_rc 2 "unknown option"
run -t;                 expect_rc 2 "-t without a value"
run -h;                 expect_out "model3d" "help lists handlers"
run --doctor;           expect_out "ok       glow" "doctor"
run the future;         expect_out "The mists part" "the future"

# --- -t and stdin ---
run -t md plain.txt;    expect_called "glow" "-t md on a file"; expect_out "plain text" "-t md on a file"
STDIN="$F/notes.md" run -t .MD
expect_called "glow -p -w 80" "-t on stdin"; expect_out "# hi" "-t on stdin spools to a file"
expect_tmp 0 "spooled stdin is cleaned up"
STDIN="$F/plain.txt" run -t json
expect_called "bat --terminal-width=80 --paging=auto --language=json -- -" "unclaimed -t type -> bat --language"
STDIN="$F/plain.txt" run; expect_out "plain text" "piped stdin -> bat"

# --- errors don't stop the other files, and are reported like cat ---
run nope.md notes.md
expect_rc 1 "missing file fails"
expect_out "scry: nope.md: No such file or directory" "missing file message"
expect_out "# hi" "files after a missing one are still shown"
rm "$STUBS/vd"
run t.csv notes.md
expect_out "'vd' not found" "missing helper names itself"
expect_called "glow" "files after a missing helper are still shown"
stub vd

# --- temp files ---
run part.stl
expect_called "viu" "stl -> rendered image"
expect_tmp 0 "3D render temp dir is cleaned up"
run -f part.stl
expect_called "qlmanage -p" "stl -f -> Quick Look"
expect_tmp 1 "temp dir kept for a detached window"
rm -rf "${T:?}"/*
run -p part.stl;        expect_silent qlmanage "stl preview is inline"
# -f extracts into a folder named for the archive, so Finder's window
# title is "a" rather than the temp dir's random name.
run -f a.tar.gz;        expect_rc 0 "tar -f"
dest="$(find "$T" -mindepth 2 -maxdepth 2 -type d)"
case "$dest" in "$T"/scry.*/a) ok ;; *) bad "tar -f extracts into a folder named a" "$(find "$T")" ;; esac
expect_called "open -R -- $dest/plain.txt" "tar -f shows that folder's contents in Finder"
if [ -f "$dest/plain.txt" ]; then ok; else bad "tar -f extracts the files" "$(find "$T")"; fi
rm -rf "${T:?}"/*
# An archive holding one folder (like GitHub's zips) opens that folder.
(cd "$F" && mkdir proj && cp plain.txt proj/ && tar -cf proj.tar.gz proj && rm -r proj)
run -f proj.tar.gz
dest="$(find "$T" -mindepth 3 -maxdepth 3 -type d -name proj)"
expect_called "open -R -- $dest/plain.txt" "a lone top-level folder opens directly"
case "$dest" in "$T"/scry.*/proj/proj) ok ;; *) bad "that folder is inside the archive's" "$(find "$T")" ;; esac
rm -rf "${T:?}"/*
(cd "$F" && mkdir hollow && tar -cf hollow.tar hollow && rmdir hollow)
run -f hollow.tar
dest="$(find "$T" -mindepth 3 -maxdepth 3 -type d -name hollow)"
expect_called "open -- $dest" "an empty folder just opens in Finder"
rm -rf "${T:?}"/*
# A zip from macOS's Compress: one folder plus __MACOSX clutter, which is
# dropped before looking for a lone folder.
(cd "$F" && mkdir -p z/pkg z/__MACOSX && cp plain.txt z/pkg/ && : > z/__MACOSX/._pkg \
    && (cd z && zip -qr ../pkg.zip pkg __MACOSX) && rm -r z)
run -f pkg.zip
dest="$(find "$T" -mindepth 2 -maxdepth 2 -type d -name pkg)"
case "$dest" in "$T"/scry.*/pkg) ok ;; *) bad "zip -f extracts into a folder named pkg" "$(find "$T")" ;; esac
if [ -e "$dest/__MACOSX" ]; then bad "zip -f drops __MACOSX" "$(find "$T")"; else ok; fi
expect_called "open -R -- $dest/pkg/plain.txt" "and opens the lone folder left"
rm -rf "${T:?}"/*

# --- previews never open anything ---
run -p doc.pdf song.ogg clip.mp4 notes.md
expect_silent qlmanage "pdf preview"
expect_silent open "video preview"
expect_called "glow -s dark" "md preview"
expect_out "doc.pdf" "summary preview names the file"

# --- user handlers ---
mkdir -p "$WORK/handlers"
printf 'scry_register mine "md" "mine"\nscry_view_mine() { echo "MINE $1"; }\n' \
    > "$WORK/handlers/mine.sh"
run notes.md;           expect_out "MINE notes.md" "user handler overrides a built-in"
printf 'scry_register markdown "x" "dup"\n' > "$WORK/handlers/mine.sh"
run notes.md;           expect_out "registered twice" "duplicate handler name"
printf 'scry_register strict "xx" "x"\nscry_view_strict() { false; echo "KEPT GOING"; }\n' \
    > "$WORK/handlers/mine.sh"
: > "$F/a.xx"
run a.xx notes.md
expect_rc 1 "a failing command fails the handler"
case "$out" in *"KEPT GOING"*) bad "set -e holds inside handlers" "$out" ;; *) ok ;; esac
expect_out "# hi" "and the next file is still shown"
printf 'scry_register j "xx" "j"\nscry_helper jq "json" "get jq from jq.dev"\nscry_view_j() { scry_require jq; }\n' \
    > "$WORK/handlers/mine.sh"
run a.xx;               expect_out "'jq' not found. get jq from jq.dev" "scry_require without a hint uses the declared one"
printf 'scry_register w "xx" "w"\nscry_view_w() { scry_open "$1"; }\nscry_preview_w() { scry_open "$1"; }\n' \
    > "$WORK/handlers/mine.sh"
run -p a.xx;            expect_silent open "a preview that asks for a window opens none"
expect_out "a.xx" "and shows the summary"
# Over ssh the view falls back to that preview, which mustn't fall back again.
SSH="1.2.3.4 5 6.7.8.9 22" run a.xx
expect_rc 0 "a window-only view and preview over ssh end"; expect_out "a.xx" "with the summary"
# Handlers written before scry_full_* chose their -f variant themselves.
printf 'scry_register old "xx" "old"\nscry_view_old() { echo "VIEW FW=$FORCE_WINDOW"; }\n' \
    > "$WORK/handlers/mine.sh"
run -f a.xx;            expect_out "VIEW FW=1" "-f without scry_full_* views, with \$FORCE_WINDOW still set"
rm -rf "$WORK/handlers"

# ===== Linux platform layer =====
PLATFORM=linux DISP=:0

# --- tools and hints ---
rm "$STUBS/bat"; stub batcat "$PRINT_INPUT"   # Debian and Ubuntu's name for bat
run plain.txt
expect_called "batcat --terminal-width=80 --paging=auto -- plain.txt" "bat is found as batcat"
expect_out "plain text" "batcat shows the file"
run -A plain.txt;       expect_called "batcat" "-A uses batcat"
run --doctor
expect_out "scry helpers (linux)" "doctor names the platform"
expect_out "ok       batcat" "doctor checks batcat"
expect_out "ok       xdg-open" "doctor checks the Linux helpers"
expect_out "ok       unzip" "doctor checks unzip, which minimal images lack"
rm "$STUBS/pandoc"
run --doctor;           expect_out "install: sudo apt install pandoc" "hints use the distro's package manager"
stub pandoc
rm "$STUBS/glow"
run notes.md;           expect_out "go install github.com/charmbracelet/glow@latest" "apt has no glow; the hint says what works"
stub glow "$PRINT_INPUT"
run -h
expect_out "default PDF app" "help describes the Linux viewers"
expect_out "open in file manager" "help says file manager, not Finder"

# --- windows open in the default app ---
run doc.pdf;            expect_called "xdg-open doc.pdf" "pdf -> default app"
run -f doc.pdf;         expect_called "xdg-open doc.pdf" "pdf -f -> default app (the macOS app name is dropped)"
run -f page.html;       expect_called "xdg-open page.html" "html -f -> default browser"
run notes.md -f
expect_called "pandoc --quiet --from=gfm --self-contained --metadata pagetitle=notes" "md -f -> rendered by pandoc"
expect_called "xdg-open $T/scry." "and opened in the browser"
expect_called "/notes.html" "as notes.html"
rm -rf "${T:?}"/*
rm "$STUBS/pandoc"
run -f notes.md
expect_rc 1 "md -f without pandoc fails"
expect_out "'pandoc' not found. sudo apt install pandoc  (renders markdown for -f)" "and says why pandoc is needed"
stub pandoc
run -f part.stl
expect_called "xdg-open $T/scry." "stl -f -> render opens in the default app"
expect_tmp 1 "temp dir kept for the detached app"
rm -rf "${T:?}"/*
run -f a.tar.gz;        expect_rc 0 "tar -f"
dest="$(find "$T" -mindepth 2 -maxdepth 2 -type d)"
expect_called "xdg-open $dest" "tar -f opens the extracted folder"
if [ -f "$dest/plain.txt" ]; then ok; else bad "tar -f extracts the files" "$(find "$T")"; fi
rm -rf "${T:?}"/*
# --- no graphical session: like ssh, nothing opens a window ---
DISP="" run -f notes.md
expect_rc 0 "no graphical session: -f still succeeds"
expect_out "-f ignored: there's no graphical session" "and says why"
expect_called "glow -p" "and views in the terminal"; expect_silent pandoc "without rendering for a window"
DISP="" run doc.pdf
expect_rc 0 "no graphical session: a pdf still succeeds"
expect_out "no window for 'doc.pdf': there's no graphical session" "and says why"
expect_out "3 pages" "with its preview"
expect_silent xdg-open "nothing is opened without a session"
stub wslview
DISP="" run doc.pdf;    expect_called "wslview doc.pdf" "WSL: wslview opens files, no DISPLAY needed"
rm "$STUBS/wslview"

# --- documents, audio and video ---
run report.docx;        expect_called "pandoc --to=plain --wrap=none report.docx" "docx -> pandoc"
run old.doc;            expect_called "antiword old.doc" "doc -> antiword"
run clip.mp4;           expect_called "mpv -- clip.mp4" "video -> mpv"
run song.ogg;           expect_called "mpv --no-video -- song.ogg" "audio -> mpv"
DISP="" run clip.mp4
expect_silent mpv "no graphical session: video doesn't start a player"
expect_out "codec_name=h264" "and shows its preview"
expect_out "mpv --vo=tct 'clip.mp4'" "and offers terminal playback"
stub plim "$PLIM_INFO"
run song.ogg;           expect_called "plim -- song.ogg" "audio -> plim"; expect_silent mpv "plim comes before mpv"
run -f song.ogg;        expect_called "plim --cover=window -- song.ogg" "audio -f -> plim's cover window"
DISP="" run -f song.ogg
expect_no_call "--cover=window" "no graphical session: no cover window"; expect_called "plim -- song.ogg" "and plim plays in the terminal"
run song.ogg song.wav song.mka
expect_called "plim -- song.ogg song.wav song.mka" "three sound files -> one plim run"
run song.ogg plain.txt song.wav song.mka
expect_seq "plim batcat plim" "sound, text, sound, sound -> plim, bat (batcat here), plim"
expect_called "plim -- song.wav song.mka" "the last two in one plim run"
run -p song.ogg;        expect_out "Title: Silence" "audio preview shows plim's info"
expect_silent mpv "and doesn't ask mpv"; expect_silent ffprobe "or ffprobe"
stub plim "$PLIM_NO_INFO"
run -p song.ogg;        expect_called "mpv --ao=null" "a plim without --info: preview asks mpv"
rm "$STUBS/mpv"
run -p song.ogg;        expect_called "ffprobe" "and ffprobe without mpv"
case "$out" in *unexpected*) bad "and plim's error isn't shown" "$out" ;; *) ok ;; esac
run song.ogg;           expect_called "plim -- song.ogg" "plim without mpv plays ogg"; expect_silent ffplay "and ffplay isn't needed"
rm "$STUBS/plim"
run clip.mp4;           expect_called "xdg-open clip.mp4" "video without mpv -> default app"
run song.ogg;           expect_called "ffplay -nodisp -autoexit -loglevel error song.ogg" "audio without mpv -> ffplay"
run song.ogg song.wav;  expect_seq "ffplay ffplay" "ffplay takes sound files one at a time"
rm "$STUBS/ffplay"
run song.ogg
expect_rc 1 "audio without mpv or ffplay fails"
expect_out "'mpv' not found. sudo apt install mpv" "and says what to install"
run --doctor;           expect_out "install: download it from https://github.com/pglockner/plim/releases" "no distro has plim; the hint says where to get it"
stub ffplay; stub mpv
run song.ogg song.wav;  expect_called "mpv --no-video -- song.ogg song.wav" "without plim, sound files group into mpv"

# --- previews ---
run -p doc.pdf clip.mp4 report.docx
expect_out "3 pages" "pdf preview counts pages with pdfinfo"
expect_called "ffprobe" "video preview asks ffprobe"
expect_out "codec_name=h264" "and shows what it says"
expect_called "pandoc" "document preview"
expect_silent xdg-open "previews open nothing"
rm "$SYSBIN/file"   # minimal Linux images don't have file(1)
run -p clip.mp4
expect_rc 0 "preview without file(1)"
case "$out" in *"not found"*) bad "no error without file(1)" "$out" ;; *) ok ;; esac
expect_out "clip.mp4" "the summary still names the file"
run --doctor;           expect_out "MISSING  file" "doctor lists file(1) on Linux"
ln -s "$(command -v file)" "$SYSBIN/file"
printf 'a\tb\n1\t2\n' > "$F/t.tsv"
run -p t.tsv;           expect_out "a  b" "tsv preview aligns on tabs"
rm "$SYSBIN/column"
run -p t.csv
expect_rc 0 "csv preview without column(1)"
expect_out "1,2" "shows the rows as they are"
run --doctor;           expect_out "install: sudo apt install bsdextrautils" "doctor names column's package"
ln -s "$(command -v column)" "$SYSBIN/column"
rm "$STUBS/apt-get" "$STUBS/antiword" "$STUBS/pandoc"; stub brew   # Homebrew as the only package manager
run --doctor
expect_out "install: brew install pandoc" "Homebrew-only hints use brew"
expect_out "antiword isn't in Homebrew" "but not for antiword, which it lacks"
rm "$STUBS/brew"; stub apt-get; stub antiword; stub pandoc

# --- installer ---
# A dry run, as if on $1 (Darwin or Linux) with Homebrew and, on Linux, apt.
install_dry() {
    local os="$1"
    shift
    stub uname "echo $os"
    out="$(env -i PATH="$STUBS:$SYSBIN" HOME="$WORK" TMPDIR="$T" \
        "$BASH_UNDER_TEST" "$ROOT/install.sh" --dry-run "$@" 2>&1 < /dev/null)"
    rc=$?
    rm "$STUBS/uname"
}
PLATFORM=installer
for b in bash id grep; do [ -e "$SYSBIN/$b" ] || ln -s "$(command -v "$b")" "$SYSBIN/$b"; done
stub brew
install_dry Darwin --yes
expect_rc 0 "macOS dry run"; expect_out "bundle --file=Brewfile.plim" "macOS: plim is a recommended helper"
# Homebrew ignores a third-party tap's formula unless it's named in full and trusted.
out="$(cat Brewfile.plim)"; expect_out 'brew "pglockner/tap/plim", trusted: true' "plim comes from its tap, trusted"
install_dry Linux --yes
expect_rc 0 "Linux dry run"
case "$out" in *"Installing helpers:"*plim*"scry helpers"*|*Brewfile.plim*) bad "Linux: no distro has plim, so it isn't installed" "$out" ;; *) ok ;; esac
install_dry Linux --with plim
expect_rc 2 "Linux: --with plim is refused"; expect_out "the plim helpers aren't for Linux" "and says why"
rm "$STUBS/brew"

# --- detection ---
case "$(uname -s)" in Darwin) host=darwin ;; *) host=linux ;; esac
PLATFORM=""
run --doctor;           expect_out "scry helpers ($host)" "the platform is detected from uname"

printf '%d passed, %d failed (%s)\n' "$pass" "$fail" "$("$BASH_UNDER_TEST" -c 'echo "bash $BASH_VERSION"')"
[ "$fail" -eq 0 ]
