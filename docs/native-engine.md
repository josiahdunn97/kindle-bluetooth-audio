# Native ARMv7 audio engine decision

## Device evidence (Colorsoft 5.19.6)

The read-only diagnostic established:

- `/mnt/us/koreader/luajit` runs and `require("ffi")` succeeds.
- No Python executable, libpython, libsbc shared/static library, or sbcenc was found under the searched `/usr`, `/opt`, and `/mnt/us/koreader` trees.
- GStreamer 1.20.6 has mixersink, filesink, audioconvert, and audioresample. Its registry reports only audio/x-sbc typefinding; no SBC encoder element was found.
- No gcc, cc, make, or cmake command is installed on the Kindle.
- `/dev/stpbt` exists. `/usr/lib/libbluetooth.so` exists, but this alone does not prove that it exposes the MediaTek controller transport needed by an A2DP source.

## Decision

Do not port the upstream Python/Bumble application as the runtime. Implement a small native ARMv7 shared library and call it from the KOReader plugin through LuaJIT FFI. Build that library off-device using a cross toolchain matched to the Kindle ELF ABI and C library.

The native component should initially have a narrow, testable interface:

1. PCM input and framing/resampling.
2. SBC encoder initialization/configuration and frame encoding.
3. A2DP media packetization with negotiated SBC parameters.
4. Controller transport kept behind a separate interface until `/dev/stpbt` behavior is validated.

The Lua plugin owns UI, process lifecycle, status, and recovery. It must not perform raw Bluetooth controller I/O from the UI thread.

## SBC implementation

Use BlueZ's SBC library (libsbc) as the primary encoder candidate. Its public API exposes `sbc_init`, `sbc_encode`, `sbc_get_codesize`, `sbc_get_frame_length`, and `sbc_finish`; the encoder accepts one complete SBC PCM block per call. BlueZ's repository identifies LGPL-2.1 licensing for the library. Keep it as a separately replaceable shared object, ship the applicable license and notices, and retain the corresponding source/build recipe. A Google `libsbc` fork is Apache-2.0 but its repository was archived in April 2026, so it is a fallback only if the BlueZ build proves unsuitable. Do not assume GStreamer audio/x-sbc typefinding means encoding is available. Do not hard-code bitpool 35: derive the selected configuration from AVDTP negotiation and enforce the peer's limits.

## ABI gate before cross-compiling

The device ELF headers now identify ELF32, little-endian, ARM machine (0x28), EABI version 5, and the system loader `/lib/ld-linux-armhf.so.3`. This is strong evidence for an ARM hard-float userspace target (armhf). The first cross-build target should therefore be ARMv7-A, Linux EABI5, hard-float, but the exact libc baseline and required ARM attributes still need confirmation before linking. The first native build must match the ELF ABI and be tested with a harmless FFI load before any audio or Bluetooth operations. `scripts/elf-abi-doctor.sh` remains available for a fuller read-only report.

## Safety boundary

No build or test step in this milestone should stop audiomgrd, replace `/usr/bin/gst-launch-1.0`, alter Bluetooth pairing records, or open `/dev/stpbt` for writes. Keep VoiceView outside the initial scope.

## Confirmed target details

Follow-up device inspection confirms ARMv7 Processor rev 4, NEON, VFPv4, ARM hard-float loader `/lib/ld-linux-armhf.so.3`, and glibc `/lib/libc.so.6`. LuaJIT's dynamic dependencies resolve against that runtime. Use an ARMv7 hard-float Linux/glibc cross toolchain as the starting point. Do not assume the Kindle's glibc symbol-version baseline matches a current desktop distribution: inspect required symbol versions and link against an appropriately old sysroot or use a carefully controlled static strategy for the SBC component. Keep the shared library's external dependencies minimal, and verify with `readelf` plus an on-device FFI load before any live audio integration.

The device's `/lib/libc.so.6` exposes version strings through `GLIBC_2.35` (the highest observed by `strings | grep '^GLIBC_'`). This is a useful upper-bound clue, not a complete symbol-version compatibility audit. The Kindle has `strings` but no `readelf` or `objdump`, so perform ELF and `GLIBC_*` requirement inspection on the build host. Prefer a sysroot no newer than glibc 2.35, and ideally match the Kindle's exact libc build once its reported GNU C Library version/build metadata is collected. Do not treat the version-string list alone as proof that every 2.35 symbol is available.