#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
mkdir -p "$TMP/run" "$TMP/proc"
: > "$TMP/initctl.log"

cat > "$TMP/gst-launch" <<'GST_ORIGINAL'
#!/bin/sh
echo original-gst-launch
GST_ORIGINAL
cat > "$TMP/gst-wrapper" <<'GST_WRAPPER'
#!/bin/sh
echo bluetooth-gst-wrapper
GST_WRAPPER
chmod +x "$TMP/gst-launch" "$TMP/gst-wrapper"

cat > "$TMP/initctl" <<'MOCK'
#!/bin/sh
printf '%s\n' "$*" >> "$BTA_INITCTL_LOG"
service=$2
case "$1" in
  status)
    value=$(sed -n "s/^$service=//p" "$BTA_JOB_STATE")
    [ "$value" = running ] && echo "$service start/running" || echo "$service stop/waiting"
    ;;
  stop)
    sed "s/^$service=.*/$service=stopped/" "$BTA_JOB_STATE" > "$BTA_JOB_STATE.tmp"
    mv "$BTA_JOB_STATE.tmp" "$BTA_JOB_STATE"
    ;;
  start)
    sed "s/^$service=.*/$service=running/" "$BTA_JOB_STATE" > "$BTA_JOB_STATE.tmp"
    mv "$BTA_JOB_STATE.tmp" "$BTA_JOB_STATE"
    ;;
  *) exit 2 ;;
esac
MOCK
chmod +x "$TMP/initctl"

# Missing engine must fail preflight before any Upstart service is touched.
if BTA_TEST_MODE=1 BTA_DEVICE=/dev/zero BTA_ENGINE="$TMP/no-engine" \
   BTA_RUN_DIR="$TMP/run" BTA_INITCTL="$TMP/initctl" \
   BTA_INITCTL_LOG="$TMP/initctl.log" BTA_PROC_ROOT="$TMP/proc" \
   BTA_GST_PATH="$TMP/gst-launch" BTA_GST_WRAPPER="$TMP/gst-wrapper" \
   sh "$ROOT/scripts/bta-supervisor.sh" preflight >/dev/null 2>&1; then
    echo "FAIL: preflight accepted a missing engine" >&2
    exit 1
fi
if [ -s "$TMP/initctl.log" ]; then
    echo "FAIL: preflight touched stock Bluetooth services" >&2
    cat "$TMP/initctl.log" >&2
    exit 1
fi

# Fake engine exercises service stop, readiness gating, wrapper install, and restore.
cat > "$TMP/engine" <<'ENGINE'
#!/bin/sh
[ "${1:-}" = --preflight ] && exit 0
ready=
while [ $# -gt 0 ]; do
  case "$1" in
    --ready-file) ready=$2; shift 2 ;;
    *) shift ;;
  esac
done
[ -n "$ready" ] || exit 3
: > "$ready"
trap 'exit 0' TERM INT
while :; do sleep 1 & wait $!; done
ENGINE
chmod +x "$TMP/engine"
printf 'btmanagerd=running\nacsbtfd=running\n' > "$TMP/jobs"

export BTA_TEST_MODE=1
export BTA_DEVICE=/dev/zero
export BTA_ENGINE="$TMP/engine"
export BTA_RUN_DIR="$TMP/run"
export BTA_INITCTL="$TMP/initctl"
export BTA_INITCTL_LOG="$TMP/initctl.log"
export BTA_JOB_STATE="$TMP/jobs"
export BTA_PROC_ROOT="$TMP/proc"
export BTA_GST_PATH="$TMP/gst-launch"
export BTA_GST_WRAPPER="$TMP/gst-wrapper"
export BTA_WAIT_SECS=3

sh "$ROOT/scripts/bta-supervisor.sh" start >/dev/null
grep -q '^phase=active$' "$TMP/run/takeover.state"
grep -q '^btmanagerd=stopped$' "$TMP/jobs"
grep -q '^acsbtfd=stopped$' "$TMP/jobs"
grep -q "bluetooth-gst-wrapper" "$TMP/gst-launch"
grep -q "$TMP/gst-launch.bta-orig" "$TMP/run/gst-launch-original.path"

pid=$(sed -n 's/^engine_pid=//p' "$TMP/run/takeover.state")
ln -s "/proc/$pid" "$TMP/proc/$pid"
sh "$ROOT/scripts/bta-supervisor.sh" stop >/dev/null
ENGINE_PID=
grep -q '^btmanagerd=running "$TMP/jobs"
grep -q '^acsbtfd=running$' "$TMP/jobs"
grep -q "original-gst-launch" "$TMP/gst-launch"
[ ! -e "$TMP/gst-launch.bta-orig" ]
[ ! -e "$TMP/run/gst-launch-original.path" ]
[ ! -e "$TMP/run/takeover.state" ]

# Recovery also repairs a backup left behind if state metadata was lost.
cp -p "$TMP/gst-launch" "$TMP/gst-launch.bta-orig"
printf '%s\n' "$TMP/gst-launch.bta-orig" > "$TMP/run/gst-launch-original.path"
cp "$TMP/gst-wrapper" "$TMP/gst-launch"
sh "$ROOT/scripts/bta-supervisor.sh" recover >/dev/null
grep -q "original-gst-launch" "$TMP/gst-launch"
[ ! -e "$TMP/gst-launch.bta-orig" ]

echo "PASS: missing backend is rejected before stock services are touched"
echo "PASS: takeover, GStreamer wrapper, and rollback restore original state"
 "$TMP/jobs"
grep -q '^acsbtfd=running$' "$TMP/jobs"
grep -q "original-gst-launch" "$TMP/gst-launch"
[ ! -e "$TMP/gst-launch.bta-orig" ]
[ ! -e "$TMP/run/takeover.state" ]

# Recovery also repairs a backup left behind if state metadata was lost.
cp -p "$TMP/gst-launch" "$TMP/gst-launch.bta-orig"
cp "$TMP/gst-wrapper" "$TMP/gst-launch"
sh "$ROOT/scripts/bta-supervisor.sh" recover >/dev/null
grep -q "original-gst-launch" "$TMP/gst-launch"
[ ! -e "$TMP/gst-launch.bta-orig" ]

echo "PASS: missing backend is rejected before stock services are touched"
echo "PASS: takeover, GStreamer wrapper, and rollback restore original state"
