# Contributing

The canonical repository is
[git.toastyx.dev/toasty/z-wgpu-native](https://git.toastyx.dev/toasty/z-wgpu-native),
which syncs automatically to
[github.com/toastyyyxd/z-wgpu-native](https://github.com/toastyyyxd/z-wgpu-native).
Use the GitHub mirror for issues and pull requests.

## Getting started

### 1. Versioning

| Branch | Zig | Tag convention |
| --- | --- | --- |
| `main` | 0.18.0-dev | `vX.Y.Z-zig0.18-dev` |
| `zig-0.17.1` | 0.17.1 | `vX.Y.Z-zig0.17.1` |

Releases are only published for tags with a `-zig` suffix (for example,
`vX.Y.Z-zig<version>`). Plain `vX.Y.Z` tags act as aliases for the stable line.

### 2. Clone with submodules

Package archives omit `vendor/`, so `-Dmode=codegen` and `-Dmode=full` require a
git checkout with submodules initialized:

```sh
git clone --recurse-submodules https://github.com/toastyyyxd/z-wgpu-native
cd z-wgpu-native
```

### 3. Enter the dev shell

All supported Zig, ZLS, Rust, and NDK toolchains are pinned in `flake.nix`:

```sh
nix develop           # Zig 0.17.1 (from zig2nix), zls, and Rust toolchain for -Dmode=full
nix develop .#android # Adds NDK r30 and Rust targets for Android builds
```

`nix develop .#android` configures `aarch64-linux-android`,
`armv7-linux-androideabi`, and `x86_64-linux-android` (emulator ABI) targeting
API 26, and exports the linker, archiver, and bindgen variables Cargo expects.

## Code layout

Keep hand-written changes out of generated files:

- **Generated (do not edit by hand):** `root.zig` and `src/` (`types.zig`,
  `handles.zig`, `callbacks.zig`, `builders.zig`, `c-wgpu.zig`). Users import
  the root re-exports or access raw declarations via `wgpu.c`.
- **Hand-written support:** `support/` (`root.zig`, `diag.zig`, `caps.zig`)
  contains helpers that persist across codegen runs.
- **Examples & scripts:** `examples/` (`compute`, `offscreen`, `window`) and
  `scripts/fetch-runtime.sh` ship in archives for reference, though example build
  steps are only created when building this repository directly.

## Build modes and options

| `-Dmode` | Behavior | Needs Clang / Cargo? |
| --- | --- | --- |
| `minimal` (default) | Uses checked-in `src/` and `root.zig` | No |
| `codegen` | Regenerates `src/` and `root.zig` from `vendor/wgpu-native` headers | Submodules only |
| `full` | Builds `wgpu-native` from `vendor/` via Cargo, then runs codegen | Yes |

### Common options

| Option | Effect |
| --- | --- |
| `-Dtest=true` | Build and install test binaries (`zig-out/bin/{abi,lib,compute,triangle,rgbw}`). Must be paired with the `test` step to execute them. |
| `-Dcore-tests=true` | Restrict tests to `abi` and `lib` (requires neither a GPU nor `libwgpu_native`). |
| `-Dheaded-tests=true` | Include windowed tests (`triangle`, `rgbw`); requires a display and GLFW/X11/Wayland. |
| `-Dwgpu=<path>` | Link a prebuilt `wgpu-native` library instead of building it (required for GPU tests under `minimal` or `codegen`). |

### Cross-compilation & overrides

| Option | Effect |
| --- | --- |
| `-Dsystem-libs=<csv>` | Comma-separated system libraries linked when `-Dwgpu` is set (empty by default). |
| `-Dforce-cross-tests` | Execute tests when cross-compiling even without emulator flags. |
| `-Dcargo-target=<triple>` | Override the Rust target triple if `triples.zig` guesses wrong. |
| `-Dc-includes=<path>` | Extra include path passed to `translate-c`. |
| `-Dtarget=`, `-Dcpu=`, `-Doptimize=` | Standard Zig compilation options. |

## Testing

The test suite is split into five binaries (verified on Zig `0.17.1`):

- **`abi` & `lib`:** Extern-struct layout checks against C headers and
  value-level unit tests. Need no GPU or runtime.
- **`compute`:** Headless Vulkan compute and sync-wrapper tests.
- **`triangle` & `rgbw`:** Windowed rendering and swapchain tests.

### Fast local loop (prebuilt runtime)

Fetch a matching runtime with `bash scripts/fetch-runtime.sh` (into `lib/`) or
point `-Dwgpu` at an existing static library:

```sh
# Core + headless compute suites
zig build test -Dtest=true -Dmode=minimal -Dwgpu=lib/libwgpu_native.a

# Include windowed triangle/rgbw suites (requires a display)
zig build test -Dtest=true -Dheaded-tests=true -Dmode=minimal -Dwgpu=lib/libwgpu_native.a
```

### Dev shell

```sh
nix develop -c zig build test -Dtest=true                     # headless suites
nix develop -c zig build test -Dtest=true -Dheaded-tests=true # + windowed suites
```

### Cross-platform / CI suites

CI runs headless suites on Ubuntu, `abi`/`lib` suites on Windows via Wine, and
`abi`/`lib` suites natively on macOS (best effort), while verifying that
codegen produces zero diff and all nine Linux/Windows/Android targets cross-build.
Windowed tests are skipped in CI because Nix-linked binaries depend on the dev
shell's glibc, whereas Github CI runners have older glibc.

```sh
# Windows ABI/value suites under Wine
nix develop .#windows-tests -c zig build test -Dtest=true -Dmode=minimal \
  -Dcore-tests=true -Dforce-cross-tests=true -Dtarget=x86_64-windows-gnu -fwine

# Native macOS ABI/value suites
nix develop -c zig build test -Dtest=true -Dmode=minimal -Dcore-tests=true
```

## Refreshing the bindings

Generated bindings are usually pinned to a single `wgpu-native` release.

1. Update submodules and run codegen inside `nix develop`:
   ```sh
   git submodule update --init --recursive
   nix develop -c zig build -Dmode=codegen
   ```
2. Verify idempotency and review the diff:
   ```sh
   nix develop -c zig build -Dmode=codegen   # second pass must leave zero diff
   git diff root.zig src/
   ```

### Codegen details

- **Always run inside `nix develop`:** `translate-c` embeds absolute include
  paths in comments inside `src/c-wgpu.zig`; running outside the pinned shell
  creates noisy path diffs even when headers haven't changed.
- **Clean regeneration:** Because `src/` is disposable and `support/` is never
  touched, `rm -rf src/ && nix develop -c zig build -Dmode=codegen codegen` is
  safe whenever you want to ensure no stale files remain.
- **Built-in checks:** Codegen runs the generator unit tests and fails on any
  allocator leaks.
