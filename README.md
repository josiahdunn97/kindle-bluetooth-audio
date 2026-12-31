# Kindle Bluetooth Audio for KOReader

An experimental, standalone Bluetooth audio stack for jailbroken Kindle devices with ARMv7 (Any kindles after 2021 in theory should work). The project is intended to route KOReader audio to Classic Bluetooth A2DP headphones and speakers without modifying KOReader or ZenOS core files. 

If anything here is useful to any projects regarding fixing Kindle Bluetooth playback through foreign applications, let me know and feel free to use anything in this repository.  

> **Status: experimental development build — hardware playback is verified with some devices but is inconsistent.** The project has working pieces of the engine, plugin, supervisor, and audio-routing path. Do not install it on a device you cannot recover.

## Current development snapshot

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

The remaining blocker is reliable media transport and audible playback on actual hardware. Current development tests have exercised SBC frame encoding and parts of RTP packet construction, but those checks do **not** prove that A2DP media packets are being transmitted over the Kindle's Bluetooth controller or accepted by the headset. Although some checks still need to be made, speakers seem to work while the testing done with Airpods 4 have been failures. The conclusion is that the airpods and kindle aren't communincating properly.

The following are hardware-validation items:

- Stable MediaTek HCI initialization and controller ownership through `/dev/stpbt`.
- Reliable Classic inquiry, pairing, bonding, and reconnection.
- AVDTP configuration and start behavior with the target headset.
- RTP packet pump startup and nonzero packet transmission during playback.
- Sustained audible output without underruns, overruns, or pipeline deadlocks.
- Clean stop, crash recovery, and reboot recovery.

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

## Build and automated checks

The build pipeline targets an ARMv7 hard-float standalone Python 3.11 runtime with Bumble and its dependencies. Automated checks cover components such as:

- Lua plugin syntax/callback behavior.
- SBC parameter negotiation and frame encoding.
- FIFO draining and buffering behavior.
- GStreamer wrapper routing and fallback.
- Supervisor preflight and rollback behavior.
- Packaging of the KOReader plugin and standalone engine.

A green CI run means that the tested build and component-level checks passed. It does **not** establish that the Kindle's MediaTek controller initializes correctly or that a headset receives audible A2DP audio.

The KOReader AppImage is not executed natively in the current build environment. KOReader compatibility checks against the `v2026.07.1` source are useful, but are not a substitute for testing the packaged plugin on a Colorsoft.

## Device test checklist

Implementations needed to finish the plugin:

- [ ] Supervisor preflight succeeds on a clean boot.
- [X] Stock Bluetooth services are stopped in the correct order and controller ownership is verified.
- [ ] Pairing/bonding and reconnect work across Kindle reboots.
- [ ] The headset accepts the negotiated AVDTP/SBC configuration.
- [ ] Starting KOReader audio causes the RTP pump to run and packet counters to increase.
- [ ] Audio is audible and sustained on AirPods 4.
- [X] Audio is audible and sustained on Soundcore 2.
- [ ] Stop, engine failure, restore, and Kindle reboot all return the device to a usable stock state.
- [ ] Reliable and clean UI that interfaces with localhost API calls.

## Third-party components and licensing

- [Bumble](https://github.com/google/bumble) — Apache License 2.0.
- BlueZ `libsbc` — LGPL-2.0-or-later.

Applicable license texts and third-party notices are included in the repository's engine licensing files. This project does not copy code from GPL-3.0 Kindle HID Passthrough.
