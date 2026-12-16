# ARMv7 native ABI probe

This is the first native milestone. It intentionally does not access Bluetooth,
GStreamer, audio devices, services, pairing data, or system paths.

## Build on a Linux build host

Install an ARM hard-float cross compiler and its sysroot, then run:

```sh
CC=arm-linux-gnueabihf-gcc ./scripts/build-armv7-probe.sh
```

The compiler must target ARMv7-A, EABI5 hard-float and a glibc baseline
compatible with the Kindle's GNU libc 2.35. The command-line architecture flags
select ARMv7-A/NEON/VFPv4; the compiler's sysroot determines glibc compatibility.
Inspect the result on the build host with `readelf -h -A -d --version-info`
and confirm that required GLIBC symbol versions do not exceed those available
on the Kindle.

## Device-side test

Copy `libbta_probe.so` to a temporary location on the Kindle and run:

```sh
/mnt/us/koreader/luajit scripts/test-armv7-probe.lua /mnt/us/tmp/libbta_probe.so
```

Verified on Kindle Colorsoft firmware 5.19.6 with KOReader's LuaJIT:

```text
kindle-bta-probe/0.1 armv7-glibc
PASS
```

The test proves that this specific ARMv7 hard-float shared object loads on the
device and that LuaJIT can call its exported functions. It does not prove SBC
encoding, `/dev/stpbt` transport, AVDTP negotiation, or audio playback.

Do not install this probe into the plugin or modify system audio components.
