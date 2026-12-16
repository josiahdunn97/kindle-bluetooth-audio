# Kindle Bluetooth Audio for KOReader

Standalone Bluetooth A2DP audio output for Kindle devices running KOReader.

## Current release status: encoder prototype only

Version 0.2 is an installable KOReader plugin prototype. It adds a **Bluetooth Audio (prototype)** item to KOReader's Tools menu and runs a small SBC encoder self-test when opened.

It does **not** yet provide Bluetooth discovery, pairing, connection management, A2DP/AVDTP negotiation, RTP streaming, or audible playback. It is not a working AirPods plugin yet.

## Target

- Kindle Colorsoft, firmware 5.19.6
- KOReader 2026.07.1
- ARMv7 hard-float / glibc 2.35
- Intended sinks: AirPods 4 (standard model) and Soundcore 2

## Safety

This prototype does not stop or restart Amazon Bluetooth services, open `/dev/stpbt`, replace GStreamer, alter pairing data, or patch ZenOS/KOReader core. Remove the plugin directory to uninstall it.

## Install

1. Extract `bluetoothaudio.koplugin` from the ZIP.
2. Copy that directory into `/mnt/us/koreader/plugins/`.
3. Restart KOReader.
4. Open Tools → Bluetooth Audio (prototype). The screen reports whether the bundled SBC encoder can load and encode a test frame.

The plugin expects `libsbc.so.1` to be in its own directory. It is built for the Colorsoft's ARMv7 hard-float ABI.

## What is verified

The Colorsoft previously loaded the same `libsbc.so.1` build through KOReader LuaJIT and encoded an SBC frame (83 bytes). The packaged plugin wrapper is a new integration layer and still needs its own on-device test. A successful encoder test does not demonstrate Bluetooth transport or playback.

## Next engineering milestones

- Validate this plugin wrapper on the Colorsoft.
- Implement and test MediaTek controller transport ownership and recovery.
- Implement audio-only AVDTP/A2DP negotiation and RTP/SBC packet delivery.
- Add pairing/connection UI and a permanent non-blocking PCM intake path.
- Verify audible playback on AirPods 4 and Soundcore 2 before calling the plugin functional.

## SBC library licensing

The bundled `libsbc.so.1` is from Debian bullseye `libsbc1` 1.5-3, source package `sbc` 1.5-3. The library implementation is LGPL-2.0-or-later. See `COPYRIGHT.txt` in the plugin directory and the Debian copyright metadata/source package:
- https://metadata.ftp-master.debian.org/changelogs/main/s/sbc/sbc_1.5-3_copyright
- https://packages.debian.org/source/bullseye/sbc

The binary is included for target-device testing, not as a claim that the complete LGPL source distribution obligations have been fulfilled for a production release. Do not redistribute a production build until the corresponding source and required notices are supplied.
