# Colorsoft runtime dependency findings

The read-only diagnostic run on the target Colorsoft (firmware 5.19.6, armv7l,
kernel 5.15.41-lab126) reported:

- `/dev/stpbt` and `/dev/uhid` are present.
- GStreamer 1.20.6 is present with `mixersink`, `filesink`, `audioconvert`,
  and `audioresample`.
- KOReader's LuaJIT executable is present at `/mnt/us/koreader/luajit`.
- Neither `python` nor `python3` was found in PATH.
- `/usr/lib/libbluetooth.so` and `liblipc.so.1` are present.
- `/usr/lib/libsbc.so.1` was not found.
- `btmanagerd` and `acsbtfd` are running; `audiomgrd` is stopped in the
  user's current ZenOS-patch state.

## Engineering consequence

The experimental upstream sender depends on Python/Bumble and libsbc, so it
is not a viable drop-in on this device based on the current evidence. The next
dependency check should look for a Python interpreter or SBC library outside
the default PATH and `/usr/lib` before choosing a packaging strategy.

If neither exists, the plugin must ship an ARMv7-compatible runtime and SBC
encoder (or implement/port an alternative), with ABI and license checks. Do
not stop the stock audio manager, replace system executables, or change
Bluetooth pairing state while resolving these dependencies.

The absence of Python from PATH is not proof that no interpreter exists
anywhere on the mounted filesystems. Likewise, the missing `/usr/lib`
soname does not prove no SBC implementation is available elsewhere.