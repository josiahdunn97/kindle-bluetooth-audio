#!/bin/sh
# Read-only Colorsoft diagnostics. Never reads Bluetooth pairing databases.
set -u
section() { printf '\n== %s ==\n' "$1"; }
section "Platform"
uname -a 2>/dev/null || true
if [ -r /etc/prettyversion.txt ]; then sed -n '1,4p' /etc/prettyversion.txt; fi
section "Bluetooth controller"
for p in /dev/stpbt /dev/uhid; do
    if [ -e "$p" ]; then ls -l "$p"; else echo "missing: $p"; fi
done
section "Bluetooth transport ownership (read-only)"
# Identify processes with an open descriptor for /dev/stpbt. Never signal them.
if [ -d /proc ]; then
    found=0
    for fd in /proc/[0-9]*/fd/*; do
        target=$(readlink "$fd" 2>/dev/null) || continue
        [ "$target" = "/dev/stpbt" ] || continue
        pid=${fd#/proc/}
        pid=${pid%%/*}
        comm=$(cat "/proc/$pid/comm" 2>/dev/null || echo "?")
        printf 'holder pid=%s comm=%s fd=%s\n' "$pid" "$comm" "${fd##*/}"
        found=1
    done
    [ "$found" -eq 1 ] || echo "No visible process currently holds /dev/stpbt"
else
    echo "/proc unavailable; cannot inspect transport holders"
fi
section "GStreamer"
if command -v gst-launch-1.0 >/dev/null 2>&1; then gst-launch-1.0 --version 2>&1 | head -3; else echo "gst-launch-1.0: missing"; fi
for element in mixersink filesink audioconvert audioresample; do
    if command -v gst-inspect-1.0 >/dev/null 2>&1 && gst-inspect-1.0 "$element" >/dev/null 2>&1; then
        echo "$element: available"
    else
        echo "$element: missing"
    fi
done
section "Runtime dependencies"
for bin in /mnt/us/koreader/luajit /usr/bin/python3 /usr/bin/python; do
    [ -x "$bin" ] && ls -l "$bin"
done
if command -v python3 >/dev/null 2>&1; then
    python3 --version 2>&1
    python3 -c 'import sys; print("python_executable=" + sys.executable); import bumble; print("bumble=available")' 2>&1 || echo "python3 Bumble import: unavailable"
elif command -v python >/dev/null 2>&1; then
    python --version 2>&1
    python -c 'import sys; print("python_executable=" + sys.executable); import bumble; print("bumble=available")' 2>&1 || echo "python Bumble import: unavailable"
else
    echo "Python interpreter: not found in PATH"
fi
for lib in /usr/lib/liblipc.so.1 /usr/lib/libsbc.so.1 /usr/lib/libbluetooth.so; do
    [ -e "$lib" ] && ls -l "$lib" || echo "missing: $lib"
done
section "Audio manager state"
if command -v initctl >/dev/null 2>&1; then initctl list 2>/dev/null | grep -i -E 'audiomgrd|btmanagerd|acsbtfd' || true; else echo "initctl unavailable"; fi
section "Existing adapter state"
for p in /usr/bin/gst-launch-1.0.real /tmp/kindle-bluetooth-audio.pcm /tmp/kindle-bluetooth-audio-pump.log; do
    [ -e "$p" ] && ls -ld "$p" || true
done
echo
echo "Diagnostics complete. Pairing keys and Bluetooth configuration were not accessed."
