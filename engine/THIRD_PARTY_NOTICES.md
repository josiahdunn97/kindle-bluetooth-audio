# Third-party notices for the experimental ARMv7 engine

The standalone engine bundle includes the following third-party software:

| Component | Version | License | Notes |
|---|---:|---|---|
| CPython (python-build-standalone) | 3.11.18 | PSF-2.0 | Precompiled ARMv7 hard-float runtime, release 20261215 |
| Google Bumble | 0.0.226 | Apache-2.0 | Bluetooth HCI, SDP, Classic pairing, AVDTP and A2DP protocol implementation |
| cryptography | 46.0.3 | Apache-2.0 OR BSD-3-Clause | ARMv7 manylinux wheel; provides the cryptographic backend used by Bumble |
| cffi | 2.0.0 | MIT | ARMv7 wheel from piwheels; required by cryptography |
| pycparser | 2.23 | BSD-3-Clause | C parser dependency used by cffi |
| pyee | 13.0.0 | MIT | Event emitter dependency |
| typing_extensions | 4.15.0 | PSF-2.0 | Typing compatibility dependency |

The Python distribution and installed wheels retain their upstream license and metadata files in the bundle. Source and license information:

- CPython: https://github.com/astral-sh/python-build-standalone
- Bumble: https://github.com/google/bumble/tree/v0.0.226
- cryptography: https://github.com/pyca/cryptography
- cffi: https://github.com/python-cffi/cffi
- pycparser: https://github.com/eliben/pycparser
- pyee: https://github.com/jfhbrook/pyee
- typing_extensions: https://github.com/python/typing_extensions

BlueZ libsbc is a device-side runtime dependency and is not redistributed in this bundle. The engine resolves it from `BTA_LIBSBC`, the plugin's `lib` directory, `/mnt/us/tmp/libsbc.so.1`, or the system library path. The target device must provide a compatible libsbc shared library.

The engine uses Bumble directly; it does not copy or link the GPL-3.0 Kindle HID Passthrough project or its A2DP pull request.
