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
mkdir -p "$TMP/run" "$TMP/proc" "$TMP/bin"
: > "$TMP/mounts"
: > "$TMP/initctl.log"

cat > "$TMP/bin/mount" <<'MOUNT'
#!/bin/sh
[ "$1" = --bind ] && [ $# -eq 3 ] || exit 2
printf '%s %s none rw,bind 0 0\n' "$2" "$3" >> "$BTA_PROC_MOUNTS"
MOUNT
cat > "$TMP/bin/umount" <<'UMOUNT'
#!/bin/sh
[ $# -eq 1 ] || exit 2
awk -v target="$1" '$2 != target' "$BTA_PROC_MOUNTS" > "$BTA_PROC_MOUNTS.tmp"
mv "$BTA_PROC_MOUNTS.tmp" "$BTA_PROC_MOUNTS"
UMOUNT
chmod +x "$TMP/bin/mount" "$TMP/bin/umount"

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

if BTA_TEST_MODE=1 BTA_DEVICE=/dev/zero BTA_ENGINE="$TMP/no-engine" \
   BTA_RUN_DIR="$TMP/run" BTA_RECOVERY_SCRIPT="$TMP/recover.sh" BTA_INITCTL="$TMP/initctl" \
   BTA_INITCTL_LOG="$TMP/initctl.log" BTA_PROC_ROOT="$TMP/proc" \
   BTA_GST_PATH="$TMP/gst-launch" BTA_GST_WRAPPER="$TMP/gst-wrapper" \
   BTA_GST_BACKUP="$TMP/gst-launch.original" BTA_PROC_MOUNTS="$TMP/mounts" PATH="$TMP/bin:$PATH" \
   sh "$ROOT/scripts/bta-supervisor.sh" preflight >/dev/null 2>&1; then
    echo "FAIL: preflight accepted a missing engine" >&2
    exit 1
fi
if [ -s "$TMP/initctl.log" ]; then
    echo "FAIL: preflight touched stock Bluetooth services" >&2
    cat "$TMP/initctl.log" >&2
    exit 1
fi
if [ -e "$TMP/recover.sh" ]; then
    echo "FAIL: failed preflight installed recovery state" >&2
    exit 1
fi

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
export BTA_RECOVERY_SCRIPT="$TMP/recover.sh"
export BTA_INITCTL="$TMP/initctl"
export BTA_INITCTL_LOG="$TMP/initctl.log"
export BTA_JOB_STATE="$TMP/jobs"
export BTA_PROC_ROOT="$TMP/proc"
export BTA_GST_PATH="$TMP/gst-launch"
export BTA_GST_WRAPPER="$TMP/gst-wrapper"
export BTA_GST_BACKUP="$TMP/gst-launch.original"
export BTA_PROC_MOUNTS="$TMP/mounts"
export PATH="$TMP/bin:$PATH"
export BTA_WAIT_SECS=3

sh "$ROOT/scripts/bta-supervisor.sh" start >/dev/null
test -x "$TMP/recover.sh"
grep -q phase=active "$TMP/run/takeover.state"
grep -q engine_script= "$TMP/run/takeover.state"
grep -q btmanagerd=stopped "$TMP/jobs"
grep -q acsbtfd=stopped "$TMP/jobs"
grep -q "$TMP/gst-wrapper $TMP/gst-launch" "$TMP/mounts"

pid=$(sed -n 's/^engine_pid=//p' "$TMP/run/takeover.state")
ln -s "/proc/$pid" "$TMP/proc/$pid"
# Use only the persistent copy to prove recovery does not depend on the plugin.
sh "$TMP/recover.sh" stop >/dev/null
ENGINE_PID=
grep -q btmanagerd=running "$TMP/jobs"
grep -q acsbtfd=running "$TMP/jobs"
grep -q original-gst-launch "$TMP/gst-launch"
[ ! -e "$TMP/gst-launch.original" ]
[ ! -s "$TMP/mounts" ]
[ ! -e "$TMP/run/takeover.state" ]

# Explicit restore must start the native stack even after takeover.state has
# been removed (the exact failure mode of a partial/crashed takeover).
printf 'btmanagerd=stopped\\nacsbtfd=stopped\\n' > "$TMP/jobs"
sh "$TMP/recover.sh" restore >/dev/null
grep -q btmanagerd=running "$TMP/jobs"
grep -q acsbtfd=running "$TMP/jobs"

# Emergency recovery without takeover.state must also restore both jobs.
printf 'btmanagerd=stopped\\nacsbtfd=stopped\\n' > "$TMP/jobs"
sh "$TMP/recover.sh" recover >/dev/null
grep -q btmanagerd=running "$TMP/jobs"
grep -q acsbtfd=running "$TMP/jobs"

# Recovery also repairs a backup left behind if state metadata was lost.
cp -p "$TMP/gst-launch" "$TMP/gst-launch.original"
printf '%s %s none rw,bind 0 0\n' "$TMP/gst-wrapper" "$TMP/gst-launch" >> "$TMP/mounts"
sh "$TMP/recover.sh" recover >/dev/null
grep -q original-gst-launch "$TMP/gst-launch"
[ ! -e "$TMP/gst-launch.original" ]

echo "PASS: missing backend is rejected before stock services are touched"
echo "PASS: persistent recovery copy unmounts wrapper and preserves original GStreamer launcher"
echo "PASS: explicit restore and state-less emergency recovery restart both native Bluetooth jobs"
