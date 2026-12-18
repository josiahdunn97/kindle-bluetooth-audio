#!/bin/sh
# Build a self-contained ARMv7 engine using precompiled CPython and wheels.
# Requires: curl, tar, sha256sum, python3, pip, arm-linux-gnueabihf-gcc/readelf.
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
READELF=${READELF:-arm-linux-gnueabihf-readelf}

command -v "$READELF" >/dev/null 2>&1 || {
  echo "ERROR: ARM cross-readelf not found: $READELF" >&2
  exit 1
}

rm -rf "$TMP" "$OUT"
mkdir -p "$TMP" "$OUT" "$SITE" "$OUT/engine"

echo "Downloading pinned CPython ARMv7 runtime..."
curl --fail --location --retry 3 --retry-delay 2 "$PYTHON_URL" -o "$ARCHIVE"
echo "$PYTHON_SHA256  $ARCHIVE" | sha256sum -c -

tar -xzf "$ARCHIVE" -C "$TMP" python
test -x "$TMP/python/bin/python3.11"
cp -a "$TMP/python/." "$RUNTIME/"

# Install the ARM hard-float libffi runtime from Debian's armhf multiarch package.
LIBFFI=/usr/lib/arm-linux-gnueabihf/libffi.so.8
if [ ! -e "$LIBFFI" ]; then
  echo "ERROR: expected ARMhf libffi at $LIBFFI" >&2
  find /usr/lib /usr/arm-linux-gnueabihf -name 'libffi.so*' -print 2>/dev/null || true
  exit 1
fi
if ! "$READELF" -h "$LIBFFI" | grep -q 'Machine:.*ARM'; then
  echo "ERROR: $LIBFFI is not an ARM library" >&2
  exit 1
fi
cp -L "$LIBFFI" "$RUNTIME/lib/libffi.so.8"

# Bundle the ARM hard-float SBC runtime beside the engine. audio.py resolves
# this as ../lib/libsbc.so.1, so the final plugin ZIP is self-contained.
LIBSBC=/usr/lib/arm-linux-gnueabihf/libsbc.so.1
if [ ! -e "$LIBSBC" ]; then
  echo "ERROR: expected ARMhf libsbc at $LIBSBC" >&2
  find /usr/lib -path '*arm-linux-gnueabihf*' -name 'libsbc.so*' -print 2>/dev/null || true
  exit 1
fi
if ! "$READELF" -h "$LIBSBC" | grep -q 'Machine:.*ARM'; then
  echo "ERROR: $LIBSBC is not an ARM library" >&2
  exit 1
fi
mkdir -p "$OUT/lib"
cp -L "$LIBSBC" "$OUT/lib/libsbc.so.1"
KINDLE_GLIBC_MAJOR=2
KINDLE_GLIBC_MINOR=35
# Highest GLIBC_<major>.<minor> symbol version required, compared numerically
# (so 2.4 < 2.35), independent of sort -V behavior.
max_glibc=$("$READELF" --version-info "$OUT/lib/libsbc.so.1" |
  grep -Eo 'GLIBC_[0-9]+[.][0-9]+' |
  sed 's/^GLIBC_//' |
  awk -F. '{ if (!seen || $1 > M || ($1 == M && $2 > m)) { M = $1; m = $2; seen = 1 } }
           END { if (seen) print M "." m }' || true)
if [ -n "$max_glibc" ]; then
  req_major=${max_glibc%%.*}
  req_minor=${max_glibc#*.}
  if [ "$req_major" -gt "$KINDLE_GLIBC_MAJOR" ] ||
     { [ "$req_major" -eq "$KINDLE_GLIBC_MAJOR" ] && [ "$req_minor" -gt "$KINDLE_GLIBC_MINOR" ]; }; then
    echo "ERROR: bundled libsbc requires GLIBC_$max_glibc, newer than Kindle glibc $KINDLE_GLIBC_MAJOR.$KINDLE_GLIBC_MINOR" >&2
    exit 1
  fi
fi
echo "PASS: bundled ARMhf libsbc (max GLIBC_${max_glibc:-none})"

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
  -DORIGINAL='"/mnt/us/btaudio/gst-launch-1.0.original"' \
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
"$READELF" -h "$OUT/python/bin/python3.11" | grep -E 'Class:|Machine:'
"$READELF" -h "$OUT/gst-launch-1.0" | grep -E 'Class:|Machine:'
"$READELF" -l "$OUT/python/bin/python3.11" | grep -E 'interpreter|Requesting program interpreter' || true
echo "PASS: assembled precompiled ARMv7 runtime bundle at $OUT"
