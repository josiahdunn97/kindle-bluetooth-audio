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
count=$#
i=0
in_sink=0
while [ "$i" -lt "$count" ]; do
    arg=$1; shift; i=$((i + 1))
    if [ "$arg" = "mixersink" ]; then
        in_sink=1
        set -- "$@" "audioconvert" "!" "audioresample" "!" "audio/x-raw,format=S16LE,layout=interleaved,rate=44100,channels=2" "!" "filesink" "location=$FIFO" "sync=false"
    elif [ "$in_sink" -eq 1 ]; then
        case "$arg" in
            "!"|--*|-*) in_sink=0; set -- "$@" "$arg" ;;
            *=*) ;;
            *) in_sink=0; set -- "$@" "$arg" ;;
        esac
    else
        set -- "$@" "$arg"
    fi
done
exec "$REAL_BIN" "$@"
