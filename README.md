# Kindle Bluetooth Audio for KOReader

Standalone Bluetooth A2DP audio output for Kindle devices running KOReader.

## Target device

- Kindle Colorsoft, firmware 5.19.6
- KOReader 2026.07.1
- ZenOS 4.4.2 (integration is intentionally not required)
- Bluetooth sinks: AirPods 4 (standard model), Soundcore 2

## Status: engineering preview — not installable yet

This repository is the implementation home. The first milestone is a safe, reversible audio interception layer for GStreamer 1.20.6. The Bluetooth transport is a separate milestone and must be validated on the Colorsoft before this is described as working.

**Do not install or run system hooks from this repository yet.** In particular, no script in this preview should stop audiomgrd, replace a system executable, or alter Bluetooth pairing data.

## Design constraints

1. No edits to ZenOS or KOReader core.
2. No HID/UHID or AVRCP dependency; audio-only A2DP.
3. Use the Colorsoft MediaTek controller via `/dev/stpbt` only after validating the controller transport.
4. Intercept GStreamer 1.20.6 `mixersink` pipelines, not legacy `gst-launch-0.10`.
5. Keep a permanent FIFO consumer so audio producers cannot deadlock when no Bluetooth sink is connected; discard PCM while disconnected.
6. Startup is transactional: verify every prerequisite before stopping/replacing any stock component; rollback on every failure.
7. Preserve the original GStreamer executable and provide an unconditional restore path.
8. Do not read, export, or modify Amazon Bluetooth pairing secrets.

## Known device facts

- `/dev/stpbt` and `/dev/uhid` exist; the design does not require UHID.
- GStreamer is 1.20.6 and includes Amazon's `mixersink` plus `filesink`.
- `/usr/bin/gst-launch-1.0` exists; `gst-launch-0.10` does not.
- No ALSA PCM device nodes were present in the diagnostic output; the intended audio path is GStreamer-to-FIFO.
- Native VoiceView audio is outside the initial scope.

## Milestones

- [x] Record target environment and safety constraints.
- [ ] Build KOReader plugin UI and lifecycle manager.
- [ ] Validate a non-installed GStreamer 1.20 mixersink adapter with executed tests; installation/backup/restore still pending.
- [x] Add a permanent FIFO drain prototype that discards PCM while disconnected; A2DP delivery is still pending.
- [ ] Extract and validate an audio-only Bumble A2DP source from the experimental upstream work.
- [x] Cross-package an ARMHF BlueZ libsbc runtime and check its ELF/glibc requirements in CI; actual encoder execution on the Colorsoft is pending.
- [x] Build and load-test the ARMv7 hard-float ABI probe on the Colorsoft (LuaJIT FFI call returned the expected value). This validates the probe ABI only, not the audio engine.
- [ ] Validate pairing, reconnect, AirPods 4, and Soundcore 2 on-device.
- [ ] Produce a signed-off installable ZIP only after recovery and audio tests pass.

## Upstream research

The experimental A2DP work in [kindle-hid-passthrough PR #247](https://github.com/zampierilucas/kindle-hid-passthrough/pull/247) is a useful protocol reference, not a drop-in plugin. It couples audio to HID changes and targets an older GStreamer launcher, so this project deliberately extracts only the audio path and reworks lifecycle/recovery.


## Current engineering checkpoint

The GStreamer adapter and read-only device doctor are in `scripts/`. The adapter is deliberately not installed by the plugin. A fake-executable test script is present, but it has not yet been executed in a verified test environment. The FIFO drain prototype is also present, but intentionally discards audio until an independently validated A2DP sender exists.

Run `sh scripts/doctor.sh` on the Kindle to collect a safe environment report. It does not inspect Bluetooth pairing keys or change system state. The latest Colorsoft report confirms GStreamer 1.20.6 and `/dev/stpbt`, but found no Python interpreter in PATH and no `/usr/lib/libsbc.so.1`. CI now successfully extracts Debian bullseye ARMHF `libsbc.so.1` (42,440 bytes) without installing it on the build host; its ELF is ARM EABI5 hard-float and it requires only GLIBC_2.4, compatible with the Kindle's glibc 2.35. `scripts/test-libsbc.lua` exercises one 44.1 kHz, joint-stereo SBC frame through LuaJIT FFI. On 2026-12-16 the Colorsoft successfully loaded the library via LuaJIT FFI and encoded one SBC frame (83 bytes). This validates the native encoder on-device, not AVDTP, RTP, `/dev/stpbt`, or audible playback. We must still package/validate the A2DP runtime and transport before implementing the sender. Do not run the adapter as a replacement for the stock GStreamer executable yet.


## Native ABI probe

A minimal C shared-library probe and LuaJIT FFI test are in `native/` and `scripts/`. The `.github/workflows/armv7-probe.yml` workflow builds it with a Debian bullseye ARM hard-float toolchain (glibc 2.31 baseline, below the Kindle's glibc 2.35) and checks the resulting ELF metadata and symbol-version ceiling. The first CI attempts exposed package mirror, script invocation, missing target headers, and missing `readelf` issues; these are now fixed. Run #7 completed successfully: the ARMv7 hard-float shared library compiled, ELF32/EABI5 and VFP register calling convention were confirmed, and no GLIBC symbol-version requirements were emitted by this minimal probe. The artifact `libbta_probe.so` was loaded on the actual Colorsoft using `/mnt/us/koreader/luajit`; `bta_probe_version()` returned `kindle-bta-probe/0.1 armv7-glibc`, and `bta_probe_add(19, 23)` returned 42 (`PASS`). This confirms that this probe loads and its exported functions can be called from the device's LuaJIT. It is not an audio engine and does not establish A2DP functionality.
