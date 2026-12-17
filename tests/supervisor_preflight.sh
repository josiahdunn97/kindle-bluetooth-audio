#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
mkdir -p "$TMP/run"
: > "$TMP/initctl.log"
cat > "$TMP/initctl" <<'MOCK'
#!/bin/sh
printf '%s\n' "$*" >> "$BTA_INITCTL_LOG"
case "$1:$2" in
  status:btmanagerd|status:acsbtfd) echo "$2 stop/waiting"; exit 0 ;;
  *) exit 0 ;;
esac
MOCK
chmod +x "$TMP/initctl"

# Missing engine must fail preflight before any Upstart service is touched.
if BTA_TEST_MODE=1 \
   BTA_DEVICE=/dev/null \
   BTA_ENGINE="$TMP/no-such-engine" \
   BTA_RUN_DIR="$TMP/run" \
   BTA_INITCTL="$TMP/initctl" \
   BTA_INITCTL_LOG="$TMP/initctl.log" \
   sh "$ROOT/scripts/bta-supervisor.sh" preflight >/dev/null 2>&1; then
    echo "FAIL: preflight accepted a missing engine" >&2
    exit 1
fi

if [ -s "$TMP/initctl.log" ]; then
    echo "FAIL: preflight touched stock Bluetooth services" >&2
    cat "$TMP/initctl.log" >&2
    exit 1
fi

echo "PASS: missing backend is rejected before stock Bluetooth services are touched"
