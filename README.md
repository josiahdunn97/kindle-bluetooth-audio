# Kindle Bluetooth Audio for KOReader

Experimental standalone Bluetooth audio stack for Kindle Colorsoft.

## Current development status: v0.4 manager + recovery layer

The KOReader plugin now exposes **Status**, **Take Over**, **Restore Kindle**, and **Emergency Recovery** actions. A separate shell supervisor owns controller takeover transactions. It records whether Amazon's `btmanagerd` and `acsbtfd` jobs were running, stops the dependent service first, verifies exclusive ownership of `/dev/stpbt`, and restores only the services that were previously running.

**The A2DP engine is not yet included.** The Take Over action deliberately refuses to stop Kindle Bluetooth services until an ARM engine is installed and passes its own preflight. The current ZIP is a manager/recovery development build, not an audio-capable release.

## Target

- Kindle Colorsoft, firmware 5.19.6
- KOReader 2026.07.1
- Linux 5.15.41-lab126, ARMv7 hard-float, glibc 2.35
- Intended sinks: AirPods 4 (standard model) and Soundcore 2

## Safety model

- No FFI or native library is loaded inside KOReader.
- Bluetooth controller access belongs to a separate engine process.
- The supervisor refuses takeover if the engine is absent or fails `--preflight`.
- It never kills an arbitrary process holding `/dev/stpbt`.
- It records original Upstart service state and restores only jobs it stopped.
- Emergency recovery is independent of KOReader and the engine binary.
- No VoiceView, HID/UHID, or AVRCP dependency is part of the audio design.
- No ZenOS or KOReader core files are patched.

## Install the manager development build

1. Download the `bluetoothaudio-koplugin-manager-v0.4` artifact from the successful **KOReader plugin package and smoke tests** GitHub Actions run.
2. Extract `bluetoothaudio.koplugin` into `/mnt/us/koreader/plugins/`.
3. Restart KOReader.
4. Open Tools → Bluetooth Audio actions.

Until the separate A2DP engine is packaged, **Take Over** will report that the backend is missing and leave Kindle Bluetooth services untouched.

## Verified hardware facts

- The Kindle's LuaJIT can load an ARMv7 hard-float `libsbc.so.1` and encode one SBC frame in a separate standalone smoke test.
- GStreamer 1.20.6 is available, including `mixersink`, `filesink`, `audioconvert`, and `audioresample`.
- `btmanagerd` was observed holding `/dev/stpbt`; `acsbtfd` was running as a dependent service.
- No A2DP negotiation, RTP streaming, or audible playback has yet been demonstrated on the Colorsoft.

## Remaining engine milestones

1. Package an isolated ARMv7 Bumble runtime and a minimal audio-only engine.
2. Validate MediaTek HCI transport ownership and controller initialization on Colorsoft.
3. Implement Classic pairing, reconnect, AVDTP endpoint discovery, and negotiated SBC configuration.
4. Implement SBC encoding, RTP packetization/timing, and a permanent PCM FIFO consumer that discards while disconnected.
5. Add GStreamer 1.20.6 interception and LIPC compatibility with atomic restore.
6. Verify audible playback on AirPods 4 and Soundcore 2.

No release will be described as a working audio plugin until audible playback is confirmed on the target Kindle.
