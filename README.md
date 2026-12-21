# Kindle Bluetooth Audio for KOReader

Experimental standalone Bluetooth audio stack for Kindle Colorsoft.

## Development status: v0.6 media resilience and native-stack recovery

The repository now contains the independent Bluetooth engine and the complete takeover/control path in source:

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

**This is not yet a verified working release.** The ARMv7 standalone build is being exercised in GitHub Actions. No successful AVDTP session or audible playback has yet been demonstrated on the Colorsoft. The MediaTek HCI bring-up path is still a device-validation risk: the engine currently opens `file:/dev/stpbt` and relies on Bumble's HCI reset/power-on sequence; it does not yet issue a separately validated MediaTek WMT initialization sequence. If controller initialization fails, the supervisor is designed to roll back.

## Target

- Kindle Colorsoft, firmware 5.19.6
- KOReader 2026.07.1
- Linux 5.15.41-lab126, ARMv7 hard-float, glibc 2.35
- Intended sinks: AirPods 4 (standard model) and Soundcore 2

## How takeover works

1. The plugin asks the supervisor to preflight the ARM engine, GStreamer wrapper, controller node, and libsbc.
2. The supervisor records whether `acsbtfd` and `btmanagerd` were running.
3. It stops `acsbtfd` before `btmanagerd`, then verifies that no process still owns `/dev/stpbt`.
4. The isolated engine opens the controller, resets/powers it through Bumble, starts the local control API, opens the PCM FIFO, and publishes a ready marker only after initialization.
5. The supervisor copies the original `gst-launch-1.0` executable to `/mnt/us/btaudio/gst-launch-1.0.original`, verifies the copy, and temporarily bind-mounts the wrapper over the system path. This does not write to the read-only `/usr` filesystem. The wrapper executes the saved original binary for normal pipelines and redirects terminal `mixersink` pipelines to the PCM FIFO only while the engine is healthy. Stop/recovery unmounts the wrapper and verifies the untouched system binary against the backup.
6. Normal Stop restores the prior service state. The explicit Restore Kindle action and Emergency Recovery are stronger: they restore the original GStreamer route and ensure both `btmanagerd` and `acsbtfd` are running, even if the takeover-state file was lost.

The engine exposes a localhost-only control API on port 8321 for status, Classic inquiry, connection/pairing, and disconnect. The KOReader plugin calls it through BusyBox `wget`.

## Safety boundaries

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

## Build and verification

GitHub Actions builds an ARMv7 hard-float standalone Python 3.11/Bumble engine, compiles the static GStreamer wrapper, tests Lua plugin callbacks, tests SBC negotiation and libsbc encoding, tests FIFO drain/back-pressure and resumable media-pump behavior, tests GStreamer wrapper fallback/routing, verifies state-less native-stack restore/recovery, and packages the KOReader plugin.

The uploaded KOReader AppImage is ARMv7, but the current container cannot execute it natively or extract its SquashFS image. KOReader source/API checks therefore run against the exact `v2026.07.1` source tag. That is not equivalent to running the AppImage.

Do not treat a green CI build as proof of hardware functionality. Required device validation remains:
- MediaTek HCI reset and stable controller ownership after stopping Amazon services.
- Classic inquiry and AirPods pairing/bonding.
- AVDTP SBC configuration accepted by the AirPods.
- Sustained RTP audio without FIFO underrun, overrun, or pipeline deadlock.
- Correct stop/recovery after engine crash and Kindle reboot.
- Audible playback on AirPods 4 and Soundcore 2.

## Third-party licensing

The engine uses Bumble (Apache-2.0) and dynamically loads BlueZ libsbc (LGPL-2.0-or-later). License texts are in `engine/licenses/`; the ARM build bundles the libsbc corresponding source package and third-party notices. The engine does not copy GPL-3.0 Kindle HID Passthrough code.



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
