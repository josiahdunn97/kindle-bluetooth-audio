# Kindle Bluetooth Audio for KOReader

An experimental, standalone Bluetooth audio stack for jailbroken Kindle Colorsoft devices. The project is intended to route KOReader audio to Classic Bluetooth A2DP headphones and speakers without modifying KOReader or ZenOS core files.

## Development status: v0.6 media resilience and native-stack recovery
> **Status: experimental development build — hardware playback is not yet verified.** The project has working pieces of the engine, plugin, supervisor, and audio-routing path, but a successful end-to-end A2DP session with audible output has not been demonstrated. Do not install it on a device you cannot recover.

## Current development snapshot

- KOReader menu controls for status, Classic scan, connect, disconnect, takeover, restore, and emergency recovery.
- Bumble-based Classic Bluetooth controller process, isolated from KOReader's LuaJIT.
- Persistent pairing-key store and Classic authentication.
- AVDTP remote sink discovery and SBC capability intersection.
- libsbc encoder configured from the selected SBC parameters.
- RTP/SBC packetization bounded by the peer MTU.
- PCM FIFO reader that drains while disconnected, applies back-pressure while streaming, and supplies paced silence during producer gaps.
- Resumable AVDTP media pump that creates a fresh packet generator after SUSPEND/START and preserves RTP sequence/timestamp state.
- Explicit native-stack restore and state-less emergency recovery that verify `btmanagerd` and `acsbtfd` return to `start/running`.
- GStreamer 1.0 wrapper that replaces only terminal `mixersink` pipelines with S16LE 44.1 kHz stereo FIFO output. It falls back to the original launcher unless the engine PID, ready marker, and heartbeat are healthy.
- Transactional supervisor that backs up/restores the original GStreamer launcher and original Upstart Bluetooth service state.
The active development target is:

- Kindle Colorsoft (2025 / first-generation Colorsoft)
- Kindle firmware 5.19.6
- KOReader 2026.07.1
- Linux 5.15.41-lab126, ARMv7 hard-float
- Primary test headset: AirPods 4 (standard model)
- Additional test speaker: Soundcore 2

The KOReader plugin provides device scanning and connection controls, status reporting, and access to the engine's recovery/restore workflow. The Bluetooth engine runs as a separate process so that Python, Bumble, and native dependencies are kept out of KOReader's LuaJIT process.

### What is implemented

- A KOReader plugin for Bluetooth device management.
- A separate Bumble-based Classic Bluetooth controller/engine.
- Persistent Classic Bluetooth pairing keys and last-device information.
- AVDTP remote-sink discovery and SBC capability negotiation.
- SBC encoding through dynamically loaded `libsbc`.
- RTP/SBC packet construction with peer-MTU-aware packet sizing.
- A continuously draining PCM FIFO reader. Audio is discarded when no Bluetooth stream is active so a producer is not left blocked by an absent consumer.
- A GStreamer launcher wrapper that redirects supported terminal `mixersink` pipelines to the PCM FIFO only while the engine is healthy; otherwise it falls back to the original launcher.
- A supervisor that records the original Bluetooth service state, checks controller ownership, manages the engine and GStreamer wrapper, and provides restore/recovery behavior.
- A localhost-only control API on port `8321`, used by the KOReader plugin through `wget`.

### What is not yet verified

The remaining blocker is reliable media transport and audible playback on actual hardware. Current development tests have exercised SBC frame encoding and parts of RTP packet construction, but those checks do **not** prove that A2DP media packets are being transmitted over the Kindle's Bluetooth controller or accepted by the headset.

In particular, the following are still hardware-validation items:

- Stable MediaTek HCI initialization and controller ownership through `/dev/stpbt`.
- Reliable Classic inquiry, pairing, bonding, and reconnection.
- AVDTP configuration and start behavior with the target headset.
- RTP packet pump startup and nonzero packet transmission during playback.
- Sustained audible output without underruns, overruns, or pipeline deadlocks.
- Clean stop, crash recovery, and reboot recovery.

The current AirPods 4 investigation has reached successful portions of the connection/AVDTP/SBC path, but tone-test playback has not produced confirmed audible output. A valid SBC frame or an AVDTP media-channel-ready log line must not be reported as proof of working audio. The Soundcore 2 is retained as a comparison device, not a claim of current end-to-end compatibility.

## Architecture

1. **KOReader UI** — The plugin presents device and engine controls. It does not load native Bluetooth libraries into LuaJIT.
2. **Supervisor** — Preflights required files and binaries, records the stock Bluetooth service state, checks access to the controller, and manages startup and rollback.
3. **Stock Bluetooth handoff** — When preflight succeeds, the supervisor stops `acsbtfd` before `btmanagerd` and checks that the controller is no longer owned by a stock process. It does not kill arbitrary processes to seize the device.
4. **Bluetooth engine** — A standalone Python/Bumble process opens `/dev/stpbt`, initializes the controller, provides the local API, and handles Classic Bluetooth, AVDTP, SBC, and RTP.
5. **PCM input** — Supported GStreamer audio pipelines are redirected to `/var/tmp/kindle_audio.fifo`. The engine drains this FIFO continuously.
6. **A2DP output** — PCM is normalized to the engine's expected format, encoded as SBC, packetized as RTP, and sent through the Bluetooth media transport.
7. **Restore** — On normal stop or recovery, the engine is stopped, the original GStreamer launcher is restored, and only stock Bluetooth services that were running before takeover are restarted.

### Important implementation details

- Controller transport: `file:/dev/stpbt` (MediaTek Kindle hardware).
- Local API: `http://127.0.0.1:8321`.
- PCM FIFO: `/var/tmp/kindle_audio.fifo`.
- Expected PCM input to the encoder: signed 16-bit little-endian, 44.1 kHz, stereo.
- Bluetooth media codec: SBC.
- The RTP/media pump is expected to start when audio is actually supplied; an idle pump before playback is not by itself a failure.
- The GStreamer wrapper must always retain a safe fallback to the original launcher when the engine is unavailable or unhealthy.

## Safety and recovery

This project temporarily takes ownership of the Kindle Bluetooth controller and changes the GStreamer launcher path. It is experimental software.

- Make sure you have a tested recovery route (for example, working USB networking/SSH) before trying it.
- Keep a copy of important Kindle data.
- Do not run another userspace Bluetooth stack at the same time.
- Do not manually kill unrelated system processes to obtain controller access.
- Do not replace the original GStreamer launcher without preserving a restorable backup.
- If preflight fails, takeover should not proceed.
- If the engine is missing, stopped, or has a stale heartbeat, the wrapper should fall back to the original GStreamer launcher.
- Use the plugin's restore/recovery action or the supervisor's documented recovery path to undo takeover. Avoid improvising service-kill commands.

No ZenOS or KOReader core files are intended to be patched. Native VoiceView output, HID/UHID, and AVRCP media-button controls are outside the project's current scope.

1. The plugin asks the supervisor to preflight the ARM engine, GStreamer wrapper, controller node, and libsbc.
2. The supervisor records whether `acsbtfd` and `btmanagerd` were running.
3. It stops `acsbtfd` before `btmanagerd`, then verifies that no process still owns `/dev/stpbt`.
4. The isolated engine opens the controller, resets/powers it through Bumble, starts the local control API, opens the PCM FIFO, and publishes a ready marker only after initialization.
5. The supervisor copies the original `gst-launch-1.0` executable to `/mnt/us/btaudio/gst-launch-1.0.original`, verifies the copy, and temporarily bind-mounts the wrapper over the system path. This does not write to the read-only `/usr` filesystem. The wrapper executes the saved original binary for normal pipelines and redirects terminal `mixersink` pipelines to the PCM FIFO only while the engine is healthy. Stop/recovery unmounts the wrapper and verifies the untouched system binary against the backup.
6. Normal Stop restores the prior service state. The explicit Restore Kindle action and Emergency Recovery are stronger: they restore the original GStreamer route and ensure both `btmanagerd` and `acsbtfd` are running, even if the takeover-state file was lost.
## Build and automated checks

The build pipeline targets an ARMv7 hard-float standalone Python 3.11 runtime with Bumble and its dependencies. Automated checks cover components such as:

- Lua plugin syntax/callback behavior.
- SBC parameter negotiation and frame encoding.
- FIFO draining and buffering behavior.
- GStreamer wrapper routing and fallback.
- Supervisor preflight and rollback behavior.
- Packaging of the KOReader plugin and standalone engine.

- No FFI or native library is loaded inside KOReader.
- The controller is owned by a separate process.
- No unknown process is killed to obtain controller ownership.
- No write to `/dev/stpbt` occurs before the stock service ownership check.
- The supervisor does not stop stock Bluetooth services unless engine preflight succeeds.
- GStreamer is backed up before replacement and restored by normal stop and emergency recovery.
- The GStreamer wrapper falls back to the saved original binary if the engine is missing, dead, or has a stale heartbeat. The wrapper is activated with a temporary bind mount; `/usr/bin/gst-launch-1.0` is never overwritten.
- No ZenOS or KOReader core files are patched.
- No HID/UHID or AVRCP dependency; headset media-button controls are out of scope.
- Native VoiceView is out of scope.
A green CI run means that the tested build and component-level checks passed. It does **not** establish that the Kindle's MediaTek controller initializes correctly or that a headset receives audible A2DP audio.

The KOReader AppImage is not executed natively in the current build environment. KOReader compatibility checks against the `v2026.07.1` source are useful, but are not a substitute for testing the packaged plugin on a Colorsoft.

GitHub Actions builds an ARMv7 hard-float standalone Python 3.11/Bumble engine, compiles the static GStreamer wrapper, tests Lua plugin callbacks, tests SBC negotiation and libsbc encoding, tests FIFO drain/back-pressure and resumable media-pump behavior, tests GStreamer wrapper fallback/routing, verifies state-less native-stack restore/recovery, and packages the KOReader plugin.
## Device test checklist

A release should not be called working until all of the following have been reproduced on a physical device:

- [ ] Supervisor preflight succeeds on a clean boot.
- [ ] Stock Bluetooth services are stopped in the correct order and controller ownership is verified.
- [ ] Bumble initializes the MediaTek controller reliably.
- [ ] Classic scan finds nearby devices.
- [ ] Pairing/bonding and reconnect work across Kindle reboots.
- [ ] The headset accepts the negotiated AVDTP/SBC configuration.
- [ ] Starting KOReader audio causes the RTP pump to run and packet counters to increase.
- [ ] Audio is audible and sustained on AirPods 4.
- [ ] Audio is audible and sustained on Soundcore 2.
- [ ] Stop, engine failure, restore, and Kindle reboot all return the device to a usable stock state.

## Third-party components and licensing

- [Bumble](https://github.com/google/bumble) — Apache License 2.0.
- BlueZ `libsbc` — LGPL-2.0-or-later.



## AirPods SBC experiment profiles

The isolated engine supports three controlled SBC profiles. The supervisor reads
`/mnt/us/btaudio/sbc-profile` at each start (one line: `A`, `B`, `C`, or
`default`). Alternatively, set `BTA_SBC_PROFILE` in the supervisor's environment.

- `A`: 44.1 kHz, joint stereo, bitpool maximum 45.
- `B`: 48 kHz, joint stereo, bitpool maximum 45.
- `C`: 44.1 kHz, stereo (not joint stereo), bitpool maximum 45.

All other SBC parameters retain the engine's existing preferences. The selected
configuration is logged and included in the engine status JSON. A requested
configuration is rejected rather than silently substituted if the peer does not
advertise the required sample rate or channel mode. Bitpool is capped at 45 and
at the peer's advertised maximum.

To switch profiles on the Kindle, stop the plugin/takeover first, write the
single letter to `/mnt/us/btaudio/sbc-profile`, and start it again. This only
changes this standalone engine's A2DP connection; it does not alter Amazon's
native VoiceView Bluetooth stream.
Applicable license texts and third-party notices are included in the repository's engine licensing files. This project does not copy code from GPL-3.0 Kindle HID Passthrough.
