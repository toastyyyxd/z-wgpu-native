# Android GLES example

A minimal full-screen Android app that renders a solid color cycle through
wgpu-native's GLES backend. It intentionally targets an old Android API level to
show compatibility.

The Java side owns a `SurfaceView` and passes its `Surface` to the native library
over JNI. The native library turns the `ANativeWindow` into a wgpu surface and
runs the render loop. `drawFrame` in `src/main.zig` is the only drawing code. It
clears the screen to a slow color cycle.

## Build

Set `ANDROID_HOME` or `ANDROID_SDK_ROOT` to an Android SDK with `build-tools`
and one `platforms/android-*` directory. The script needs `zig`, `adb`, JDK
tools, and Python 3 on `PATH`.

```sh
./build-apk.sh
adb install -r build/panel.apk
adb shell am start -n dev.z_wgpu_native.panel/.MainActivity
adb logcat -s wgpu-panel
```

The first run fetches `libwgpu_native.a` for `aarch64-linux-android` into `lib/`.
`API=27 ./build-apk.sh` changes the minimum SDK from 25.

The manifest targets API 27 and supports API 25. The default Zig target is
`aarch64-linux-android.29` because Zig 0.17.1 only links dynamic Android object
code at API 29 or newer without a bionic sysroot. The device linker loads the
result on older releases when the library does not use newer libc symbols.

On first run, `build-apk.sh` pulls bionic, `libandroid.so`, `liblog.so`, and
`libunwind.so` from the connected device into `lib/system-libs`. `build.zig`
links these object files so the shared object gets the right `@LIBC` symbol
versions and `DT_NEEDED` entries. Set `ANDROID_LIBS` to use an NDK sysroot
instead.

The instance enables only the GL backend. Old devices can expose a Vulkan loader
without a usable Vulkan driver, and a failed Vulkan surface attempt can stop the
GL surface from connecting. `gl_fence_behaviour = .auto_finish` avoids
`glFenceSync` crashes on old drivers.

## Using it as a template

- Replace `drawFrame` in `src/main.zig` for real rendering.
- Add a `MotionEvent` listener in `MainActivity` and forward it through a JNI
  method to handle input. JNI names use the
  `Java_<package>_<class>_<method>` mangling.
- The native loop polls the `ANativeWindow` size and reconfigures the surface.
  Extend `surfaceChanged` in `MainActivity` if you want explicit resize events.
- The build packages `arm64-v8a` only. Extend `build-apk.sh` and `build.zig` to
  add another ABI.

The manifest sets `android:extractNativeLibs="true"` so compressed native
libraries load. Remove it and store `libpanel.so` uncompressed and aligned if you
prefer direct mmap from the APK.
