# A2DP engine and transport decision

## Confirmed Colorsoft environment

- Kindle Colorsoft, firmware 5.19.6, kernel 5.15.41-lab126, ARMv7 hard-float.
- /mnt/us/koreader/luajit can load and call a native ARMv7 shared library through FFI. The on-device probe passed.
- glibc is 2.35; loader is /lib/ld-linux-armhf.so.3.
- GStreamer 1.20.6 provides Amazon's mixersink, filesink, audioconvert, and audioresample.
- /dev/stpbt exists. acsbtfd and btmanagerd were observed running; audiomgrd was stopped/waiting.
- No Python runtime, libsbc, or SBC encoder element was found in the inspected device paths.
- /usr/lib/libbluetooth.so exists, but that does not prove it can use the MediaTek /dev/stpbt transport or provide an A2DP source.

## Engine direction

Do not attempt to implement the full AVDTP/A2DP protocol stack from scratch in the small probe library. The more practical route is to package an isolated userspace Bluetooth engine (Bumble) as a standalone ARM executable and keep the KOReader plugin as its supervisor/UI. LuaJIT FFI remains useful for narrow native helpers, but the passing probe is not an audio engine.

The experimental upstream [A2DP pull request #247](https://github.com/zampierilucas/kindle-hid-passthrough/pull/247) contains a reference for a Bumble A2DP source, FIFO PCM intake, and libsbc encoding. It is still an unmerged experiment; its pull-request ARM build failed, and its code must not be treated as a verified Colorsoft solution. In particular:
- Its build uses a bundled Python 3.11/Nuitka runtime because the Kindle has no Python.
- Its SBC encoder currently initializes a fixed bitpool rather than consuming the negotiated peer bitpool. That must be corrected before relying on it.
- Its audio interception targets legacy gst-launch-0.10, whereas this Colorsoft has GStreamer 1.20.6 and gst-launch-1.0.
- Its MediaTek transport setup attempts to evict holders of /dev/stpbt and stop acsbtfd/btmanagerd through initctl. A standalone plugin therefore needs explicit ownership, state capture, bounded startup, and guaranteed restoration; it must never kill shared Wi-Fi/CONSYS processes or assume that the HCI device is free.

## SBC encoder

BlueZ libsbc is the current encoder candidate. The repository now has a passing CI step that stages Debian bullseye ARMHF libsbc 1.5-3. Its ELF is EABI5 hard-float and requires GLIBC_2.4, below the Colorsoft's glibc 2.35. A LuaJIT FFI smoke test is packaged separately for on-device execution; the encoder has not yet been run on the Colorsoft. The library implementation is LGPL-2.0-or-later; see the Debian copyright metadata and corresponding source package before redistributing it in a release. Keep the library separate, include its LGPL-2.0-or-later notices/source obligations, and derive the SBC configuration from AVDTP negotiation rather than hard-coding a bitpool.

## Audio path and lifecycle

The intended audio-only path is:

1. KOReader/GStreamer 1.20.6 sends raw PCM from mixersink to a FIFO adapter.
2. A permanent consumer owns the FIFO even when no Bluetooth sink is connected, discarding PCM while disconnected so playback producers never block.
3. The A2DP engine resamples PCM, encodes SBC using the negotiated parameters, packetizes RTP, and streams over AVDTP.
4. The plugin owns enable/disable, status, scan/pair/connect/disconnect, and recovery. It does not depend on HID/UHID or AVRCP.

Before any system integration, implement a transactional service supervisor that:
- records which stock Bluetooth services were running before takeover;
- stops only the services required to release /dev/stpbt, using their service manager;
- refuses takeover if a critical shared connectivity process holds the transport;
- verifies that the new engine opened and initialized the controller before changing audio routing;
- restores the original GStreamer executable and restarts only services it stopped on every failure/disable path;
- has an independent recovery command that works even if KOReader or the plugin crashes.

Do not stop services, replace GStreamer binaries, or write to /dev/stpbt until the supervisor and rollback path are tested. Never read, export, or modify Amazon pairing secrets. Native VoiceView remains out of scope.


## On-device SBC milestone (2026-12-16)

The Colorsoft test package was copied to `/mnt/us/tmp/` and run with KOReader's LuaJIT. Output:

```text
PASS: libsbc loaded
PASS: encoded one SBC frame (83 bytes)
```

This is a real successful SBC encode on the target Kindle. The smoke test's bitpool value is only a test setting; production code must take the SBC configuration from the AVDTP negotiation. The next milestone is an audio-only A2DP transport/runtime that can negotiate with a sink and send encoded frames. No Bluetooth service takeover or system binary replacement is authorized by this result.


## Colorsoft controller ownership observation (2026-12-16)

A read-only `/proc/*/fd` scan on the target found exactly one visible holder of `/dev/stpbt`: PID 2206, `btmanagerd`. `acsbtfd` was running (PID 2297) but was not seen holding the node. `audiomgrd` was `stop/waiting`. This confirms the stock Bluetooth manager owns the controller device at the time of the scan. It does not establish whether `initctl stop btmanagerd` is safe, whether the job respawns, whether `acsbtfd` is a dependent service, or whether the manager restores cleanly. Do not stop either service as part of installation or testing until job definitions, dependencies, and a tested rollback/restart procedure are understood.


## v0.4 supervisor integration

The plugin now exposes four actions backed by a standalone shell supervisor. The supervisor's engine contract is explicit: the ARM executable must accept `--preflight`, then `--transport file:/dev/stpbt --ready-file PATH --status-file PATH`, and create the ready marker only after controller initialization. The supervisor does not infer readiness from a process merely existing. It refuses to stop `btmanagerd` or `acsbtfd` if the engine is missing or its preflight fails.

This closes part of the service-ownership/recovery design, but it does not supply the engine. The next implementation unit is the independent Bumble-based Classic/A2DP source process. The upstream Bumble project is Apache-2.0; the separate KHP A2DP pull request is GPL-3.0 and is not copied into this MIT-licensed repository. The new engine will use Bumble APIs directly rather than importing KHP code.
