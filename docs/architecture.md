# Architecture and implementation plan

## Why the upstream A2DP patch is not copied wholesale

The experimental upstream PR combines A2DP with HID/UHID, AVRCP media-key forwarding, persistent HID state, and a legacy `gst-launch-0.10` wrapper. This project is audio-only and the target Colorsoft exposes `gst-launch-1.0` (GStreamer 1.20.6). We will port the audio transport concepts, not transplant its system modifications.

## Runtime components

- **KOReader plugin:** user-facing status, enable/disable, diagnostics, connect/disconnect.
- **Supervisor:** owns process lifecycle and a lock; startup validates every dependency before touching stock services.
- **GStreamer adapter:** a wrapper at a project-controlled path, activated only after a verified backup and atomic replacement strategy are available. It rewrites only invocations containing a `mixersink` token.
- **PCM pump:** owns a persistent FIFO reader. While disconnected it drains and discards PCM. While connected it feeds a bounded queue; it must not accumulate stale audio.
- **A2DP source:** Bumble controller transport over the MediaTek device, classic ACL security, AVDTP source endpoint, negotiated SBC parameters, RTP/SBC packetization.
- **Recovery:** idempotent stop, restore, and startup rollback. A watchdog detects a dead PCM pump or A2DP process and restores stock audio rather than leaving a dead-end wrapper.

## Critical startup ordering

1. Acquire exclusive lock and verify root, writable mount capability, binaries, libraries, and device node.
2. Verify the original GStreamer binary is present and hashable; create and verify a backup.
3. Start the LIPC compatibility service in isolation and verify its service registration and required properties.
4. Create the FIFO and start the permanent drain process.
5. Install/activate the wrapper atomically.
6. Only then consider stopping the stock audio manager. This is the last and most reversible transition, and only after the replacement service has passed readiness checks.
7. Start the Bluetooth transport and report ready only after AVDTP is streaming.

Any failure unwinds in reverse order. Restore must not depend on the KOReader plugin being alive.

## Audio format strategy

Do not use Python `audioop`: it is removed from newer Python releases and is unnecessary on this target. Prefer GStreamer conversion/resampling in the intercepted pipeline to a single SBC-friendly PCM format, then validate exact caps and frame boundaries at the FIFO reader. Negotiate SBC bitpool and channel mode with each sink rather than hard-coding a bitpool.

## Disconnection behavior

The FIFO consumer is independent of the Bluetooth connection. It continuously drains data when no sink is connected. This prevents a blocked FIFO writer from freezing the originating player. On reconnect, begin with fresh PCM; never replay buffered samples from before the connection.

## Acceptance tests

- Non-`mixersink` GStreamer commands are byte-for-byte argument pass-through.
- `mixersink` pipeline conversion preserves all unrelated options and produces expected caps.
- FIFO writer never blocks indefinitely while Bluetooth is disconnected.
- Repeated start/stop and forced process death always restore stock GStreamer and stock audio manager state.
- Pair, reconnect, and stream test separately on AirPods 4 and Soundcore 2.
- KOReader restart and Kindle reboot do not leave the wrapper installed unless the supervisor has verified every dependency.
- VoiceView is not part of the initial acceptance scope.


## Implemented supervisor milestone (v0.4)

`scripts/bta-supervisor.sh` is packaged as `bin/bta-supervisor.sh` inside the KOReader plugin. It provides `status`, `preflight`, `start`, `stop`, and `recover` operations. Takeover is transactional: preflight requires the external engine before any stock job is stopped; the original running state of `btmanagerd` and `acsbtfd` is recorded; `acsbtfd` is stopped before `btmanagerd`; the script refuses to continue if any process still owns `/dev/stpbt`; and engine readiness is bounded by a timeout. Failure rolls back the engine and restores the original job state.

The KOReader menu exposes status, takeover, restore, and emergency recovery. The current backend is intentionally absent, so a start attempt exits at preflight without changing Kindle services. CI tests that refusal path and the four menu callbacks. This is lifecycle infrastructure, not an A2DP stack.
