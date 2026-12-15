#!/usr/bin/env bash
# Build examples/android into a debug-signed APK.
# Requires zig, adb, JDK tools, and Python 3 on PATH, plus an Android SDK in
# ANDROID_HOME or ANDROID_SDK_ROOT.
#
# Usage:
#   ./build-apk.sh
#   API=27 ./build-apk.sh
set -euo pipefail
cd "$(dirname "$0")"

SDK="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-}}"
if [[ -z "$SDK" ]]; then
  echo "error: set ANDROID_HOME or ANDROID_SDK_ROOT to an Android SDK" >&2
  exit 1
fi

BT="$(ls -d "$SDK"/build-tools/* 2>/dev/null | sort -V | tail -n 1)"
PLATFORM="$(ls -d "$SDK"/platforms/android-* 2>/dev/null | sort -V | tail -n 1)"
if [[ -z "$BT" || -z "$PLATFORM" ]]; then
  echo "error: could not find build-tools/ and platforms/ under $SDK" >&2
  exit 1
fi
JAR="$PLATFORM/android.jar"

API="${API:-25}"
ABI=arm64-v8a
OUT=build
ZIG="${ZIG:-zig}"

# 1. wgpu-native runtime for Android (release asset), once.
if [[ ! -f lib/libwgpu_native.a ]]; then
  ( cd ../.. && bash scripts/fetch-runtime.sh \
      --target aarch64-linux-android --dest examples/android/lib )
fi

# 1b. Bionic/link stubs. Zig needs the real system libs (or NDK stubs) so the
#     shared object carries `@LIBC` symbol versions and DT_NEEDED entries; an
#     unversioned `environ`/`dlopen` is rejected by Android's linker. Default
#     is to pull the handful of public libs from the connected device.
ANDROID_LIBS="${ANDROID_LIBS:-$PWD/lib/system-libs}"
if [[ ! -f "$ANDROID_LIBS/libc.so" ]]; then
  ABI="$(adb shell getprop ro.product.cpu.abi | tr -d '\r')"
  case "$ABI" in
    arm64-v8a) LIBDIR=/system/lib64 ;;
    armeabi-v7a|armeabi) LIBDIR=/system/lib ;;
    *) echo "error: unsupported device ABI '$ABI'; set ANDROID_LIBS" >&2; exit 1 ;;
  esac
  mkdir -p "$ANDROID_LIBS"
  for name in libc.so libdl.so libm.so libandroid.so liblog.so libunwind.so; do
    adb pull "$LIBDIR/$name" "$ANDROID_LIBS/" >/dev/null
  done
fi

# 2. Native shared object. Zig links it without libc; see build.zig.
"$ZIG" build -Doptimize=ReleaseSmall \
  -Dwgpu="$PWD/lib/libwgpu_native.a" \
  -Dandroid-libs="$ANDROID_LIBS"

# 3. Java -> classes.jar -> classes.dex.
rm -rf "$OUT"
mkdir -p "$OUT/classes" "$OUT/dex" "$OUT/apk/lib/$ABI"
mapfile -t SOURCES < <(find java -name '*.java')
javac --release 8 -classpath "$JAR" -d "$OUT/classes" "${SOURCES[@]}"
jar cf "$OUT/classes.jar" -C "$OUT/classes" .
"$BT/d8" --release --min-api "$API" --lib "$JAR" --output "$OUT/dex" "$OUT/classes.jar"

# 4. Manifest -> base APK (aapt2 writes the binary AndroidManifest.xml).
"$BT/aapt2" link \
  -o "$OUT/base.apk" \
  -I "$JAR" \
  --manifest AndroidManifest.xml \
  --min-sdk-version "$API" \
  --target-sdk-version 27 \
  --version-code 1 \
  --version-name 1.0

# 5. Add the dex and the native library, then align.
cp "$OUT/dex/classes.dex" "$OUT/apk/classes.dex"
cp zig-out/lib/libpanel.so "$OUT/apk/lib/$ABI/libpanel.so"
python3 - "$OUT/base.apk" "$OUT/apk" "$OUT/unsigned.apk" <<'PY'
import os
import sys
import zipfile

base, staging, out = sys.argv[1:4]
with zipfile.ZipFile(base) as src, zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as dst:
    for info in src.infolist():
        dst.writestr(info, src.read(info.filename))
    for root, _dirs, files in os.walk(staging):
        for name in sorted(files):
            path = os.path.join(root, name)
            dst.write(path, os.path.relpath(path, staging))
PY
"$BT/zipalign" -f -p 4 "$OUT/unsigned.apk" "$OUT/aligned.apk"

# 6. Debug signing key + signature (v1/v2 via apksigner).
if [[ ! -f debug.keystore ]]; then
  keytool -genkeypair \
    -keystore debug.keystore \
    -storepass android -keypass android \
    -alias androiddebugkey \
    -keyalg RSA -keysize 2048 -validity 10000 \
    -dname "CN=Android Debug,O=Android,C=US"
fi
"$BT/apksigner" sign \
  --ks debug.keystore \
  --ks-pass pass:android --key-pass pass:android \
  --out "$OUT/panel.apk" \
  "$OUT/aligned.apk"

rm -f "$OUT/unsigned.apk" "$OUT/aligned.apk"
echo
echo "built $OUT/panel.apk"
echo "install: adb install -r $OUT/panel.apk"
echo "launch:  adb shell am start -n dev.z_wgpu_native.panel/.MainActivity"
