# Examples

Three standalone programs that go from an empty `main` to a working result.
They are intentionally small and self-contained; the test suites in `tests/`
cover more of the API.

## Prerequisites

The bindings need the wgpu-native runtime library. From a checkout:

```sh
# Download a prebuilt runtime into lib/ (or run: zig build -Dmode=full)
scripts/fetch-runtime.sh

# Build the bindings and all examples
zig build examples
```

`-Dwgpu=<path>` overrides the runtime location. On NixOS link the Vulkan
loader explicitly and (for the window example) GLFW:

```sh
zig build examples \
    -Dvulkan=/path/to/vulkan-loader/lib \
    -Dglfw=/path/to/glfw/lib
```

A runtime fetched into `lib/` is picked up automatically; on other systems the
examples rely on the Vulkan loader being in the dynamic linker's search path.

## Programs

| Step | What it shows |
| --- | --- |
| `zig build example-compute` | headless compute: storage buffer, dispatch, `onSubmittedWorkDoneSync`, `mapSync`, result check |
| `zig build example-offscreen` | render a fullscreen triangle to a texture, padded readback, `mapSync`, write `example-out.png` |
| `zig build example-window` | GLFW window → surface, swapchain resize, render loop, `present` |

```
examples/
  common/png.zig       minimal RGBA8 PNG encoder used by the offscreen example
  common/surface.zig   GLFW → Wayland/X11/Windows surface creation
  common/vulkan.zig    NixOS Vulkan ICD lookup (no-op elsewhere)
  compute/main.zig     headless compute
  offscreen/main.zig   offscreen render + readback + PNG
  window/main.zig      windowed render loop
```

Notes:

- `example-offscreen` writes `example-out.png` in the working directory.
- The window example needs `-Dglfw=<dir containing libglfw.so>`; close it with
  Escape.
- `zig build examples` compiles every example (including the window one when
  `-Dglfw` is given).
- Examples use the same sync wrappers, diagnostics and capability helpers the
  documentation recommends, so they can be copied as-is.
