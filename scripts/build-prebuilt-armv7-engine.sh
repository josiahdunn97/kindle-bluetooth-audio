#!/bin/sh
# Build a self-contained ARMv7 engine using precompiled CPython and wheels.
# Requires: curl, tar, sha256sum, python3, pip, arm-linux-gnueabihf-gcc, readelf.
set -eu

PYTHON_RELEASE=20261215
PYTHON_VERSION=3.11.18
PYTHON_ARCHIVE="cpython-${PYTHON_VERSION}+${PYTHON_RELEASE}-armv7-unknown-linux-gnueabihf-install_only_stripped.tar.gz"
PYTHON_URL="https://github.com/astral-sh/python-build-standalone/releases/download/${PYTHON_RELEASE}/${PYTHON_ARCHIVE}"
PYTHON_SHA256=5e06b0814fe58e176ada96220ae17f099fc30b6761b9c979ab37d849697a77be

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
OUT=${1:-$ROOT/build/engine/bin}
case "$OUT" in /*) ;; *) OUT="$ROOT/$OUT" ;; esac
TMP=${TMPDIR:-/tmp}/kindle-bta-build
ARCHIVE=$TMP/$PYTHON_ARCHIVE
RUNTIME=$OUT/python
SITE=$RUNTIME/lib/python3.11/site-packages

rm -rf "$TMP" "$OUT"
mkdir -p "$TMP" "$OUT" "$SITE" "$OUT/engine"

echo "Downloading pinned CPython ARMv7 runtime..."
curl --fail --location --retry 3 --retry-delay 2 "$PYTHON_URL" -o "$ARCHIVE"
echo "$PYTHON_SHA256  $ARCHIVE" | sha256sum -c -

# install_only_stripped archives already rewrite python/install/* to python/*.
tar -xzf "$ARCHIVE" -C "$TMP" python
test -x "$TMP/python/bin/python3.11"
cp -a "$TMP/python/." "$RUNTIME/"

# CFFI's ARMv7 wheel links dynamically to libffi.so.8. Bundle the matching
# ARM hard-float runtime library so the engine is independent of host packages.
LIBFFI=$(find /usr/arm-linux-gnueabihf /usr/lib -type f -o -type l 2>/dev/null |
  grep '/libffi\.so\.8\([.0-9]*\)\?
echo "Installing pure-Python Bumble and runtime dependencies..."
python3 -m pip install --disable-pip-version-check --no-deps --no-compile --only-binary=:all: \
  --target "$SITE" pyee==13.0.0 typing_extensions==4.15.0 pycparser==2.23 bumble==0.0.226

echo "Installing the CPython 3.11 ARMv7 cryptography wheel..."
printf '%s\n' \
  'cryptography==46.0.3 --hash=sha256:e5bf0ed4490068a2e72ac03d786693adeb909981cc596425d09032d372bcc849' \
  > "$TMP/armv7-requirements.txt"
python3 -m pip install --disable-pip-version-check --no-deps --no-compile --require-hashes \
  --only-binary=:all: \
  --platform manylinux_2_28_armv7l \
  --implementation cp --python-version 3.11 --abi abi3 \
  --target "$SITE" -r "$TMP/armv7-requirements.txt"

echo "Installing the pinned ARMv7 CFFI backend from piwheels..."
python3 -m pip install --disable-pip-version-check --no-deps --no-compile \
  --only-binary=:all: --index-url https://www.piwheels.org/simple \
  --platform linux_armv7l --implementation cp --python-version 3.11 --abi cp311 \
  --target "$SITE" cffi==2.0.0

cp "$ROOT/engine/main.py" "$OUT/engine/main.py"
cp "$ROOT/engine/audio.py" "$OUT/engine/audio.py"
cp "$ROOT/engine/THIRD_PARTY_NOTICES.md" "$OUT/THIRD_PARTY_NOTICES.md"

cat > "$OUT/bta-engine" <<'LAUNCHER'
#!/bin/sh
set -eu
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
export PYTHONHOME="$HERE/python"
export PYTHONPATH="$HERE/engine"
export PYTHONNOUSERSITE=1
export LD_LIBRARY_PATH="$HERE/python/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
exec "$HERE/python/bin/python3.11" "$HERE/engine/main.py" "$@"
LAUNCHER
chmod 755 "$OUT/bta-engine"

echo "Cross-compiling static ARMv7 GStreamer wrapper..."
arm-linux-gnueabihf-gcc -static -s -O2 -Wall -Wextra -Werror \
  "$ROOT/engine/gst_wrapper.c" -o "$OUT/gst-launch-1.0"

echo "Smoke-testing the ARM runtime under QEMU..."
QEMU_ARM=$(command -v qemu-arm-static || command -v qemu-arm || true)
if [ -z "$QEMU_ARM" ]; then
  echo "ERROR: qemu-arm-static or qemu-arm is required for the cross-runtime smoke test" >&2
  exit 1
fi
PYTHONHOME="$RUNTIME" PYTHONPATH="$OUT/engine" \
LD_LIBRARY_PATH="$RUNTIME/lib:/usr/arm-linux-gnueabihf/lib" \
  "$QEMU_ARM" -L /usr/arm-linux-gnueabihf "$RUNTIME/bin/python3.11" -c \
  'import audioop, bumble, cryptography, cffi, _cffi_backend; import bumble.crypto as bc; import bumble.crypto.cryptography as cc; print("Bumble crypto backend:", bc.EccKey.__module__); print("cryptography version:", cryptography.__version__); print("CFFI version:", cffi.__version__); assert bc.EccKey is cc.EccKey, "Bumble selected its built-in crypto fallback"; print("PASS: ARM Python, Bumble cryptography/CFFI backend and audioop imports")'
PYTHONHOME="$RUNTIME" PYTHONPATH="$OUT/engine" \
LD_LIBRARY_PATH="$RUNTIME/lib:/usr/arm-linux-gnueabihf/lib" \
  "$QEMU_ARM" -L /usr/arm-linux-gnueabihf "$RUNTIME/bin/python3.11" \
  "$OUT/engine/main.py" --help >/dev/null

file "$OUT/python/bin/python3.11" "$OUT/gst-launch-1.0"
readelf -h "$OUT/python/bin/python3.11" | grep -E 'Class:|Machine:'
readelf -h "$OUT/gst-launch-1.0" | grep -E 'Class:|Machine:'
readelf -l "$OUT/python/bin/python3.11" | grep -E 'interpreter|Requesting program interpreter' || true
echo "PASS: assembled precompiled ARMv7 runtime bundle at $OUT"
 | head -n 1 || true)
if [ -z "$LIBFFI" ]; then
  echo "ERROR: ARMv7 libffi.so.8 was not installed in the cross sysroot" >&2
  exit 1
fi
cp -L "$LIBFFI" "$RUNTIME/lib/libffi.so.8"

echo "Installing pure-Python Bumble and runtime dependencies..."
python3 -m pip install --disable-pip-version-check --no-deps --no-compile --only-binary=:all: \
  --target "$SITE" pyee==13.0.0 typing_extensions==4.15.0 pycparser==2.23 bumble==0.0.226

echo "Installing the CPython 3.11 ARMv7 cryptography wheel..."
printf '%s\n' \
  'cryptography==46.0.3 --hash=sha256:e5bf0ed4490068a2e72ac03d786693adeb909981cc596425d09032d372bcc849' \
  > "$TMP/armv7-requirements.txt"
python3 -m pip install --disable-pip-version-check --no-deps --no-compile --require-hashes \
  --only-binary=:all: \
  --platform manylinux_2_28_armv7l \
  --implementation cp --python-version 3.11 --abi abi3 \
  --target "$SITE" -r "$TMP/armv7-requirements.txt"

echo "Installing the pinned ARMv7 CFFI backend from piwheels..."
python3 -m pip install --disable-pip-version-check --no-deps --no-compile \
  --only-binary=:all: --index-url https://www.piwheels.org/simple \
  --platform linux_armv7l --implementation cp --python-version 3.11 --abi cp311 \
  --target "$SITE" cffi==2.0.0

cp "$ROOT/engine/main.py" "$OUT/engine/main.py"
cp "$ROOT/engine/audio.py" "$OUT/engine/audio.py"
cp "$ROOT/engine/THIRD_PARTY_NOTICES.md" "$OUT/THIRD_PARTY_NOTICES.md"

cat > "$OUT/bta-engine" <<'LAUNCHER'
#!/bin/sh
set -eu
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
export PYTHONHOME="$HERE/python"
export PYTHONPATH="$HERE/engine"
export PYTHONNOUSERSITE=1
export LD_LIBRARY_PATH="$HERE/python/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
exec "$HERE/python/bin/python3.11" "$HERE/engine/main.py" "$@"
LAUNCHER
chmod 755 "$OUT/bta-engine"

echo "Cross-compiling static ARMv7 GStreamer wrapper..."
arm-linux-gnueabihf-gcc -static -s -O2 -Wall -Wextra -Werror \
  "$ROOT/engine/gst_wrapper.c" -o "$OUT/gst-launch-1.0"

echo "Smoke-testing the ARM runtime under QEMU..."
QEMU_ARM=$(command -v qemu-arm-static || command -v qemu-arm || true)
if [ -z "$QEMU_ARM" ]; then
  echo "ERROR: qemu-arm-static or qemu-arm is required for the cross-runtime smoke test" >&2
  exit 1
fi
PYTHONHOME="$RUNTIME" PYTHONPATH="$OUT/engine" \
LD_LIBRARY_PATH="$RUNTIME/lib:/usr/arm-linux-gnueabihf/lib" \
  "$QEMU_ARM" -L /usr/arm-linux-gnueabihf "$RUNTIME/bin/python3.11" -c \
  'import audioop, bumble, cryptography, cffi, _cffi_backend; import bumble.crypto as bc; import bumble.crypto.cryptography as cc; print("Bumble crypto backend:", bc.EccKey.__module__); print("cryptography version:", cryptography.__version__); print("CFFI version:", cffi.__version__); assert bc.EccKey is cc.EccKey, "Bumble selected its built-in crypto fallback"; print("PASS: ARM Python, Bumble cryptography/CFFI backend and audioop imports")'
PYTHONHOME="$RUNTIME" PYTHONPATH="$OUT/engine" \
LD_LIBRARY_PATH="$RUNTIME/lib:/usr/arm-linux-gnueabihf/lib" \
  "$QEMU_ARM" -L /usr/arm-linux-gnueabihf "$RUNTIME/bin/python3.11" \
  "$OUT/engine/main.py" --help >/dev/null

file "$OUT/python/bin/python3.11" "$OUT/gst-launch-1.0"
readelf -h "$OUT/python/bin/python3.11" | grep -E 'Class:|Machine:'
readelf -h "$OUT/gst-launch-1.0" | grep -E 'Class:|Machine:'
readelf -l "$OUT/python/bin/python3.11" | grep -E 'interpreter|Requesting program interpreter' || true
echo "PASS: assembled precompiled ARMv7 runtime bundle at $OUT"
