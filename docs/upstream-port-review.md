# Upstream A2DP port review

The experimental A2DP work in PR #247 provides useful evidence that a MediaTek Kindle can stream A2DP through Bumble and `/dev/stpbt`, but it is not safe to transplant directly.

## Findings that affect this port

- The upstream PCM implementation imports Python `audioop`. That module is unavailable in Python 3.13+, so its ARM runtime version must be checked before reuse.
- The upstream GStreamer wrapper targets `gst-launch-0.10`; the Colorsoft reports GStreamer 1.20.6 and `gst-launch-1.0`.
- The upstream host integrates AVDTP with AVRCP and UHID media-key forwarding. This project must not require UHID or HID channels for audio.
- The upstream SBC encoder uses ctypes against libsbc and a fixed bitpool. We will not copy its struct layout or hard-coded bitpool without checking the exact libsbc ABI and negotiating capabilities with the sink.
- Its FIFO consumer is part of the connected streaming session. This project separates FIFO draining from Bluetooth connection state so disconnecting cannot block the GStreamer writer.

## Porting rule

Use the upstream implementation as a protocol reference, then independently validate each layer: controller HCI transport, classic ACL authentication, AVDTP discovery/capability negotiation, SBC configuration, RTP timing, and reconnect. No pairing secrets are exported or copied.
