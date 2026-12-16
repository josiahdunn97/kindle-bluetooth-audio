# GStreamer interception milestone

The wrapper in `scripts/gst-launch-wrapper.sh` is a non-installed adapter for GStreamer 1.20.6. It requires the untouched stock executable as `GST_REAL_BIN`. It does not modify `/usr/bin`, stop `audiomgrd`, or touch pairing records.

Without a `mixersink` element it execs the stock binary with the original argument vector. With `mixersink`, it replaces that sink and its properties with conversion/resampling elements and a FIFO filesink producing interleaved S16LE, 44.1 kHz, stereo PCM.

`scripts/pcm_drain.py` is a first-stage FIFO consumer. It opens the FIFO read/write so opening does not wait for a Bluetooth peer and drains PCM continuously. At this milestone it intentionally discards samples: this validates that producers do not deadlock while no Bluetooth sink is connected. It is not an A2DP sender and does not produce audible Bluetooth output.

Run local wrapper tests with `sh tests/test_gst_wrapper.sh`. Before device integration, verify the Colorsoft has `audioconvert` and `audioresample`, and test against a copy of the stock binary. The plugin does not install or activate this wrapper.
