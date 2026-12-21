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

cat > "$TMP/gst-launch.original" <<'ORIGINAL'
#!/bin/sh
printf '%s\n' "$0" > "$ARGV0_FILE"
printf '%s\n' "$@" > "$ARGS_FILE"
ORIGINAL
chmod +x "$TMP/gst-launch.original"

cc -Wall -Wextra -Werror -O2 \
  -DREADY="\"$TMP/engine.ready\"" \
  -DPIDFILE="\"$TMP/engine.pid\"" \
  -DSTATUS="\"$TMP/engine.status\"" \
  -DPCM_FIFO="\"$TMP/audio.fifo\"" \
  -DORIGINAL="\"$TMP/gst-launch.original\"" \
  -o "$TMP/gst-wrapper" "$ROOT/engine/gst_wrapper.c"

# Without a healthy engine, even mixersink pipelines must go to stock GStreamer.
ARGS_FILE="$TMP/fallback.args" ARGV0_FILE="$TMP/fallback.argv0" "$TMP/gst-wrapper" -e fdsrc '!' mixersink stream-type=Music
grep -Fxq "$TMP/gst-launch.original" "$TMP/fallback.argv0"
grep -q '^mixersink$' "$TMP/fallback.args"

# Emulate the supervised engine process and wait until exec has installed argv[0].
bash -c 'exec -a /tmp/engine/main.py sleep 60' &
ENGINE_PID=$!
printf '%s\n' "$ENGINE_PID" > "$TMP/engine.pid"
: > "$TMP/engine.ready"
: > "$TMP/engine.status"
i=0
while [ "$i" -lt 50 ]; do
    if tr '\000' ' ' < "/proc/$ENGINE_PID/cmdline" 2>/dev/null | grep -q '/engine/main.py'; then
        break
    fi
    i=$((i + 1))
    sleep 0.02
done
tr '\000' ' ' < "/proc/$ENGINE_PID/cmdline" | grep -q '/engine/main.py'

ARGS_FILE="$TMP/routed.args" ARGV0_FILE="$TMP/routed.argv0" "$TMP/gst-wrapper" -e fdsrc '!' mixersink stream-type=Music
grep -Fxq "$TMP/gst-launch.original" "$TMP/routed.argv0"
grep -q '^audioconvert$' "$TMP/routed.args"
grep -q '^audioresample$' "$TMP/routed.args"
grep -q '^audio/x-raw,format=S16LE,rate=44100,channels=2,layout=interleaved$' "$TMP/routed.args"
grep -Fxq "location=$TMP/audio.fifo" "$TMP/routed.args"
grep -q '^sync=true$' "$TMP/routed.args"
if grep -q '^mixersink$' "$TMP/routed.args"; then
    echo "FAIL: mixersink was not replaced" >&2
    exit 1
fi

echo "PASS: wrapper uses writable original launcher backup and falls back when engine is unhealthy"
echo "PASS: wrapper rewrites only terminal mixersink pipelines to paced PCM FIFO output"
