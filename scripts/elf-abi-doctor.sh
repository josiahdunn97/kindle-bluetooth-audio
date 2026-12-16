#!/bin/sh
# Read-only ELF ABI report for choosing a compatible off-device ARM toolchain.
set -u
inspect() {
    path=$1
    [ -r "$path" ] || return 0
    echo
    echo "--- $path ---"
    printf 'ELF ident: '
    od -An -tx1 -N16 "$path" 2>/dev/null | tr -s ' '
    printf 'e_machine bytes (offset 18): '
    od -An -tx1 -j18 -N2 "$path" 2>/dev/null | tr -s ' '
    printf 'e_flags bytes (offset 36): '
    od -An -tx1 -j36 -N4 "$path" 2>/dev/null | tr -s ' '
    if command -v readelf >/dev/null 2>&1; then
        readelf -h "$path" 2>/dev/null | grep -E 'Class:|Data:|Machine:|Flags:' || true
        readelf -l "$path" 2>/dev/null | grep -i interpreter || true
    fi
    if command -v ldd >/dev/null 2>&1; then
        ldd "$path" 2>&1 | head -12
    fi
}
echo '=== Runtime ABI ==='
uname -m
inspect /mnt/us/koreader/luajit
inspect /usr/bin/gst-launch-1.0
inspect /usr/lib/libbluetooth.so
echo
echo '=== Dynamic loader candidates ==='
for p in /lib/ld-* /lib/ld-linux* /lib/arm-linux-gnueabi* /lib/arm-linux-gnueabihf*; do
    [ -e "$p" ] && ls -ld "$p"
done
echo
echo '=== C runtime candidates ==='
for p in /lib/libc.so.6 /usr/lib/libc.so.6 /lib/libc.musl-* /usr/lib/libc.musl-*; do
    [ -e "$p" ] && ls -l "$p"
done
echo
echo 'Read-only ABI inspection complete.'
