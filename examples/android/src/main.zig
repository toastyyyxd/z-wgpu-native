//! Native side of the Android GLES example.
//!
//! `MainActivity` owns a `SurfaceView` and calls `nativeRender(Surface)` on a
//! dedicated thread. This library converts the surface to an `ANativeWindow`,
//! creates a wgpu surface, and runs a full-screen color cycle. Replace
//! `drawFrame` with real rendering.
//!
//! The build links bionic system libraries from object files. It does not need
//! an NDK sysroot.

const std = @import("std");
const wgpu = @import("z_wgpu_native");

const log_tag: [:0]const u8 = "wgpu-panel";

const android = struct {
    extern fn ANativeWindow_fromSurface(env: ?*anyopaque, surface: ?*anyopaque) ?*anyopaque;
    extern fn ANativeWindow_acquire(window: ?*anyopaque) void;
    extern fn ANativeWindow_release(window: ?*anyopaque) void;
    extern fn ANativeWindow_getWidth(window: ?*anyopaque) c_int;
    extern fn ANativeWindow_getHeight(window: ?*anyopaque) c_int;
    extern fn __android_log_write(prio: c_int, tag: [*:0]const u8, text: [*:0]const u8) c_int;
};

const log_info: c_int = 4;
const log_error: c_int = 6;

fn log(prio: c_int, comptime fmt: []const u8, args: anytype) void {
    var buf: [512]u8 = undefined;
    const text = std.fmt.bufPrintSentinel(&buf, fmt, args, 0) catch return;
    _ = android.__android_log_write(prio, log_tag, text.ptr);
}

fn logInfo(comptime fmt: []const u8, args: anytype) void {
    log(log_info, fmt, args);
}

fn logError(comptime fmt: []const u8, args: anytype) void {
    log(log_error, fmt, args);
}

/// bionic's nanosleep; left to the dynamic linker like the libandroid calls.
const timespec = extern struct { tv_sec: i64, tv_nsec: i64 };
extern fn nanosleep(req: *const timespec, rem: ?*timespec) c_int;

fn sleepMs(ms: u32) void {
    var ts = timespec{ .tv_sec = 0, .tv_nsec = @as(i64, ms) * std.time.ns_per_ms };
    _ = nanosleep(&ts, null);
}

/// Set by `nativeStop` from the UI thread while `nativeRender` runs on its own.
var stop_requested = std.atomic.Value(bool).init(false);

export fn Java_dev_z_1wgpu_1native_panel_MainActivity_nativeRender(
    env: ?*anyopaque,
    clazz: ?*anyopaque,
    surface: ?*anyopaque,
) void {
    _ = clazz;

    const window = android.ANativeWindow_fromSurface(env, surface) orelse {
        logError("ANativeWindow_fromSurface returned null", .{});
        return;
    };
    android.ANativeWindow_acquire(window);
    defer android.ANativeWindow_release(window);

    stop_requested.store(false, .release);
    render(window) catch |err| {
        logError("render failed: {s}", .{@errorName(err)});
    };
}

export fn Java_dev_z_1wgpu_1native_panel_MainActivity_nativeStop(
    env: ?*anyopaque,
    clazz: ?*anyopaque,
) void {
    _ = env;
    _ = clazz;
    stop_requested.store(true, .release);
}

fn render(window: ?*anyopaque) !void {
    const gpa = std.heap.page_allocator;
    var threaded: std.Io.Threaded = .init_single_threaded;
    const io = threaded.io();

    // GL only. wgpu-core creates a surface for every enabled backend. Old
    // Android devices can expose a Vulkan loader without a usable driver. The
    // Vulkan surface attempt leaves the ANativeWindow connected, after which the
    // GL surface cannot connect (EGL_BAD_ALLOC).
    // auto_finish avoids glFenceSync, which crashes on old drivers. It is
    // harmless on drivers with working fences.
    var instance_desc: wgpu.InstanceDescriptorWithInstanceExtras = .{
        .backends = .{ .gl = true },
        .gl_fence_behaviour = .auto_finish,
    };
    const instance = wgpu.Instance.create(instance_desc.descriptor());
    defer instance.release();

    var surface_desc: wgpu.SurfaceDescriptorWithSurfaceSourceAndroidNativeWindow = .{ .window = window };
    const surface = instance.createSurface(surface_desc.descriptor());
    defer surface.release();

    var adapters: [8]?*wgpu.handles.Adapter = @splat(null);
    const adapter_count = instance.enumerateAdapters(null, @ptrCast(&adapters));
    if (adapter_count == 0) return error.NoAdapter;

    var picked: ?*wgpu.handles.Adapter = null;
    var caps: wgpu.SurfaceCapabilities = undefined;
    for (adapters[0..adapter_count]) |maybe_adapter| {
        const adapter = maybe_adapter orelse continue;
        if (surface.getCapabilities(adapter)) |adapter_caps| {
            picked = adapter;
            caps = adapter_caps;
            break;
        } else |err| {
            logInfo("adapter rejected surface: {s}", .{@errorName(err)});
        }
    }
    const adapter = picked orelse return error.NoCompatibleAdapter;
    defer adapter.release();
    defer wgpu.handles.surfaceCapabilitiesFreeMembers(caps);

    var device_response = try instance.requestDeviceSync(io, gpa, adapter, null);
    defer device_response.deinit(gpa);
    const device = try device_response.tryDevice();
    defer device.release();
    const queue = device.getQueue();
    defer queue.release();

    if (caps.format_count == 0) return error.NoSurfaceFormats;
    var format = caps.formats[0];
    for (caps.formats[0..caps.format_count]) |candidate| {
        if (candidate == .bgra8_unorm or candidate == .rgba8_unorm) {
            format = candidate;
            break;
        }
    }

    var width: u32 = @intCast(@max(android.ANativeWindow_getWidth(window), 1));
    var height: u32 = @intCast(@max(android.ANativeWindow_getHeight(window), 1));

    var config: wgpu.SurfaceConfiguration = .{
        .device = device,
        .format = format,
        .usage = .{ .render_attachment = true },
        .width = width,
        .height = height,
        .alpha_mode = .auto,
        .present_mode = .fifo,
    };
    surface.configure(&config);
    defer surface.unconfigure();
    logInfo("configured {d}x{d} {s}", .{ width, height, @tagName(format) });

    var frame: u64 = 0;
    while (!stop_requested.load(.acquire)) {
        const new_width: u32 = @intCast(@max(android.ANativeWindow_getWidth(window), 1));
        const new_height: u32 = @intCast(@max(android.ANativeWindow_getHeight(window), 1));
        if (new_width != width or new_height != height) {
            width = new_width;
            height = new_height;
            config.width = width;
            config.height = height;
            surface.configure(&config);
            logInfo("resized to {d}x{d}", .{ width, height });
        }

        var surface_texture: wgpu.SurfaceTexture = .{};
        surface.getCurrentTexture(&surface_texture);
        if (surface_texture.status != .success_optimal and surface_texture.status != .success_suboptimal) {
            if (surface_texture.texture) |texture| texture.release();
            sleepMs(8);
            continue;
        }
        const texture = surface_texture.texture.?;
        defer texture.release();
        const view = texture.createView(null);
        defer view.release();

        drawFrame(device, queue, view, frame);

        try surface.present();
        frame += 1;
        if (frame % 120 == 0) {
            logInfo("frame {d} ({d}x{d})", .{ frame, width, height });
        }
        sleepMs(16);
    }
}

/// Replace this with real rendering.
fn drawFrame(device: *wgpu.handles.Device, queue: *wgpu.handles.Queue, view: *wgpu.handles.TextureView, frame: u64) void {
    const phase: f32 = @floatFromInt(frame % 300);
    const t: f32 = phase / 300.0;

    const encoder = device.createCommandEncoder(null);
    defer encoder.release();

    var pass_descriptor: wgpu.RenderPassDescriptor = .{};
    pass_descriptor.setColorAttachments(&.{.{
        .view = view,
        .depth_slice = wgpu.DEPTH_SLICE_UNDEFINED,
        .load_op = .clear,
        .store_op = .store,
        .clear_value = .{
            .r = 0.05 + 0.35 * t,
            .g = 0.10 + 0.20 * (1.0 - t),
            .b = 0.25 + 0.25 * t,
            .a = 1.0,
        },
    }});
    const pass = encoder.beginRenderPass(&pass_descriptor);
    pass.end();
    pass.release();

    const command_buffer = encoder.finish(null);
    defer command_buffer.release();
    queue.submit(&.{command_buffer});
}
