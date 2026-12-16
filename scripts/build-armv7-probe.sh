#!/bin/sh
set -eu

: "${CC:=arm-linux-gnueabihf-gcc}"
: "${OUT:=build/armv7}"

mkdir -p "$OUT"
"$CC" \
  -std=c11 -O2 -fPIC -fvisibility=hidden \
  -march=armv7-a -mfpu=neon-vfpv4 -mfloat-abi=hard \
  -Wall -Wextra -Werror \
  -shared -Wl,-soname,libbta_probe.so \
  -o "$OUT/libbta_probe.so" native/bta_probe.c

printf 'Built %s\n' "$OUT/libbta_probe.so"
