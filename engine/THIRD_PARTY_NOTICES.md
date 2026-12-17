# Third-party notices for the experimental ARMv7 engine

The standalone engine includes or uses the following third-party software:

| Component | Version | License | Notes |
|---|---:|---|---|
| Google Bumble | 0.0.226 | Apache-2.0 | Bluetooth HCI, SDP, Classic pairing, AVDTP and A2DP protocol implementation |
| BlueZ libsbc | Debian Bookworm package version selected at build time | LGPL-2.0-or-later | SBC encoder loaded dynamically through ctypes; replaceable shared library |
| Python | 3.11 | PSF-2.0 | Standalone runtime used by the isolated engine |
| Nuitka | Build-time version | Apache-2.0 | Builds the isolated Python runtime |
| pyserial / pyee / other Bumble dependencies | Locked by Bumble 0.0.226 dependency resolution | See bundled package license inventory | Runtime dependencies |

The Apache-2.0 and LGPL-2.0-or-later license texts are included in this directory. The ARMv7 engine bundle also includes the corresponding libsbc source package and per-package license metadata. Bumble source and license: https://github.com/google/bumble/tree/v0.0.226. libsbc source package: https://sources.debian.org/src/sbc/.

The engine uses Bumble directly; it does not copy or link the GPL-3.0 Kindle HID Passthrough project or its A2DP pull request.
