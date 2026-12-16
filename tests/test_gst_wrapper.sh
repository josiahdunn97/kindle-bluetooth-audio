#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
cat > "$TMP/fake-gst" <<'EOF'
#!/bin/sh
printf '<%s>\\n' "$@" > "$CAPTURE"
EOF
chmod +x "$TMP/fake-gst"
export GST_REAL_BIN="$TMP/fake-gst" CAPTURE="$TMP/args" KINDLE_AUDIO_FIFO="$TMP/audio.fifo"
"$ROOT/scripts/gst-launch-wrapper.sh" -v videotestsrc '!' fakesink
grep -Fx '<-v>' "$CAPTURE" >/dev/null
grep -Fx '<videotestsrc>' "$CAPTURE" >/dev/null
grep -Fx '<fakesink>' "$CAPTURE" >/dev/null
! grep -F 'audioconvert' "$CAPTURE" >/dev/null
"$ROOT/scripts/gst-launch-wrapper.sh" -v audiotestsrc '!' mixersink stream-type=Music sync=true
grep -Fx '<audioconvert>' "$CAPTURE" >/dev/null
grep -Fx '<audioresample>' "$CAPTURE" >/dev/null
grep -Fx '<audio/x-raw,format=S16LE,layout=interleaved,rate=44100,channels=2>' "$CAPTURE" >/dev/null
grep -Fx "<location=$TMP/audio.fifo>" "$CAPTURE" >/dev/null
! grep -F 'stream-type=Music' "$CAPTURE" >/dev/null
[ -p "$TMP/audio.fifo" ]
echo "wrapper tests passed"
