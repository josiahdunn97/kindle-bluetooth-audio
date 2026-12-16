#!/bin/sh
# Audio-only GStreamer 1.20 adapter. Not installed automatically.
# Requires GST_REAL_BIN to point at the untouched stock gst-launch-1.0 binary.
set -eu
REAL_BIN="${GST_REAL_BIN:-/usr/bin/gst-launch-1.0.real}"
FIFO="${KINDLE_AUDIO_FIFO:-/tmp/kindle-bluetooth-audio.pcm}"
if [ ! -x "$REAL_BIN" ]; then echo "Bluetooth Audio: stock GStreamer binary not found: $REAL_BIN" >&2; exit 127; fi
has_sink=0
for arg in "$@"; do [ "$arg" = "mixersink" ] && has_sink=1; done
[ "$has_sink" -eq 1 ] || exec "$REAL_BIN" "$@"
if [ -e "$FIFO" ] && [ ! -p "$FIFO" ]; then echo "Bluetooth Audio: refusing to replace non-FIFO path: $FIFO" >&2; exit 1; fi
if [ ! -p "$FIFO" ]; then (umask 000; mkfifo "$FIFO") || { echo "Bluetooth Audio: could not create FIFO: $FIFO" >&2; exit 1; }; fi
# POSIX sh has no arrays. Build a safely single-quoted argument vector so
# each original argument remains in order and whitespace is preserved.
quote_arg() {
    escaped=$(printf "%s" "$1" | sed "s/'/'\\\\''/g")
    printf "'%s'" "$escaped"
}
newargs=""
append_arg() {
    quoted=$(quote_arg "$1")
    if [ -n "$newargs" ]; then newargs="$newargs $quoted"; else newargs=$quoted; fi
}
count=$#
i=0
in_sink=0
while [ "$i" -lt "$count" ]; do
    arg=$1
    shift
    i=$((i + 1))
    if [ "$arg" = "mixersink" ]; then
        in_sink=1
        append_arg "audioconvert"
        append_arg "!"
        append_arg "audioresample"
        append_arg "!"
        append_arg "audio/x-raw,format=S16LE,layout=interleaved,rate=44100,channels=2"
        append_arg "!"
        append_arg "filesink"
        append_arg "location=$FIFO"
        append_arg "sync=false"
    elif [ "$in_sink" -eq 1 ]; then
        case "$arg" in
            "!"|--*|-*) in_sink=0; append_arg "$arg" ;;
            *=*) ;;
            *) in_sink=0; append_arg "$arg" ;;
        esac
    else
        append_arg "$arg"
    fi
done
eval "set -- $newargs"
exec "$REAL_BIN" "$@"
