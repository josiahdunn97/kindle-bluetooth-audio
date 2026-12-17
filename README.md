# Kindle Bluetooth Audio for KOReader

Experimental standalone Bluetooth A2DP output for Kindle devices running KOReader.

## Current status: safe-mode recovery build

Version 0.3 removes the native SBC/FFI load from KOReader's process. This change is in response to a reported KOReader crash with the 0.2 prototype. The safe-mode build provides only a Tools-menu status message; it does not stream audio.

**Do not use the 0.2 prototype.** It is withdrawn pending investigation of the native-library integration crash.

## Target

- Kindle Colorsoft, firmware 5.19.6
- KOReader 2026.07.1
- ARMv7 hard-float / glibc 2.35
- Intended sinks: AirPods 4 (standard model) and Soundcore 2

## Safety

The 0.3 plugin does not load FFI or native libraries, open `/dev/stpbt`, stop/restart Amazon Bluetooth services, replace GStreamer, alter pairing data, or patch ZenOS/KOReader core. Remove `bluetoothaudio.koplugin` to uninstall it.

## Install the safe-mode build

1. Download the `bluetoothaudio-koplugin-safe-v0.3` artifact from the successful **KOReader plugin package** GitHub Actions run.
2. Extract `bluetoothaudio.koplugin` into `/mnt/us/koreader/plugins/`.
3. Restart KOReader.
4. Open Tools → Bluetooth Audio (safe mode).

This is a crash-isolation build, not a functional A2DP player.

## Verified hardware facts

- The Kindle's LuaJIT can load an ARMv7 hard-float `libsbc.so.1` and encode one SBC frame in a separate standalone smoke test.
- That standalone result does not validate the FFI wrapper's ABI layout inside the plugin.
- The Colorsoft was observed with `btmanagerd` holding `/dev/stpbt`; no controller takeover is implemented.
- The device has GStreamer 1.20.6. No A2DP negotiation, RTP packetization, or AirPods playback has been demonstrated.

## Engineering milestones

1. Isolate and reproduce the 0.2 crash outside KOReader before reintroducing any native library.
2. Build the audio engine as a separate supervised process, not an in-process FFI component.
3. Implement MediaTek controller transport and safe ownership/recovery.
4. Implement audio-only AVDTP/A2DP negotiation, negotiated SBC settings, RTP packetization, and a permanent non-blocking PCM intake.
5. Add pairing/connection controls and verify audible playback on AirPods 4 and Soundcore 2.

No release will be described as a working audio plugin until audible playback is confirmed on the target Kindle.

## GitHub Actions

The **KOReader plugin package** workflow validates Lua syntax, checks that the plugin entry point does not load FFI or touch system services, builds a ZIP, and uploads it as an artifact. The ARMv7 probe workflow separately builds native test artifacts. A passing package workflow is not evidence of Bluetooth functionality.
