#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d)
ENGINE_PID=
cleanup() {
    if [ -n "$ENGINE_PID" ]; then kill "$ENGINE_PID" 2>/dev/null || :; fi
    rm -rf "$TMP"
}
trap cleanup EXIT HUP INT TERM

cat > "$TMP/original-gst" <<'ORIGINAL'
#!/bin/sh
printf '%s\n' "$@" > "$ARGS_FILE"
ORIGINAL
chmod +x "$TMP/original-gst"

cc -O2 \
  -DORIGINAL="\"$TMP/original-gst\"" \
  -DREADY="\"$TMP/engine.ready\"" \
  -DPIDFILE="\"$TMP/engine.pid\"" \
  -DSTATUS="\"$TMP/engine.status\"" \
  -DPCM_FIFO="\"$TMP/audio.fifo\"" \
  -o "$TMP/gst-wrapper" "$ROOT/engine/gst_wrapper.c"

# Without a healthy engine, even mixersink pipelines must go to stock GStreamer.
ARGS_FILE="$TMP/fallback.args" "$TMP/gst-wrapper" -e fdsrc '!' mixersink stream-type=Music
grep -q '^mixersink$' "$TMP/fallback.args"

# Emulate the supervised engine process and its fresh heartbeat.
bash -c 'exec -a engine.dist/main.bin sleep 60' &
ENGINE_PID=$!
printf '%s\n' "$ENGINE_PID" > "$TMP/engine.pid"
: > "$TMP/engine.ready"
: > "$TMP/engine.status"

ARGS_FILE="$TMP/routed.args" "$TMP/gst-wrapper" -e fdsrc '!' mixersink stream-type=Music
grep -q '^audioconvert$' "$TMP/routed.args"
grep -q '^audioresample$' "$TMP/routed.args"
grep -q '^audio/x-raw,format=S16LE,rate=44100,channels=2,layout=interleaved$' "$TMP/routed.args"
grep -q '^location=/tmp/audio.fifoif grep -q '^mixersink$' "$TMP/routed.args"; then
    echo "FAIL: mixersink was not replaced" >&2
    exit 1
fi

echo "PASS: wrapper falls back to stock GStreamer without a healthy engine"
echo "PASS: wrapper rewrites only terminal mixersink pipelines to the PCM FIFO"
 "$TMP/routed.args"
grep -q '^sync=trueif grep -q '^mixersink$' "$TMP/routed.args"; then
    echo "FAIL: mixersink was not replaced" >&2
    exit 1
fi

echo "PASS: wrapper falls back to stock GStreamer without a healthy engine"
echo "PASS: wrapper rewrites only terminal mixersink pipelines to the PCM FIFO"
 "$TMP/routed.args"
if grep -q '^mixersink$' "$TMP/routed.args"; then
    echo "FAIL: mixersink was not replaced" >&2
    exit 1
fi

echo "PASS: wrapper falls back to stock GStreamer without a healthy engine"
echo "PASS: wrapper rewrites only terminal mixersink pipelines to the PCM FIFO"
