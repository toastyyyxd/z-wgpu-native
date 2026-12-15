//! Windowed example: GLFW window -> Wayland/X11/Windows surface, swapchain,
//! render loop. Press Escape to quit.
//!
//! Build (also needs the GLFW library):
//!   zig build example-window -Dwgpu=lib/libwgpu_native.a -Dglfw=/path/to/glfw/lib

const std = @import("std");
const builtin = @import("builtin");
const wgpu = @import("z_wgpu_native");
const common = @import("examples_common");

const glfw = struct {
    extern "c" fn glfwInit() c_int;
    extern "c" fn glfwTerminate() void;
    extern "c" fn glfwCreateWindow(width: c_int, height: c_int, title: [*:0]const u8, monitor: ?*anyopaque, share: ?*anyopaque) ?*anyopaque;
    extern "c" fn glfwDestroyWindow(window: ?*anyopaque) void;
    extern "c" fn glfwWindowShouldClose(window: ?*anyopaque) c_int;
    extern "c" fn glfwPollEvents() void;
    extern "c" fn glfwGetFramebufferSize(window: ?*anyopaque, width: *c_int, height: *c_int) void;
    extern "c" fn glfwGetKey(window: ?*anyopaque, key: c_int) c_int;

    const press: c_int = 1;
    const key_escape: c_int = 256;
};

const start_width = 1280;
const start_height = 720;

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const io = init.io;

    if (glfw.glfwInit() == 0) return error.GlfwInitFailed;
    defer glfw.glfwTerminate();

    const window = glfw.glfwCreateWindow(start_width, start_height, "z-wgpu-native window example", null, null) orelse
        return error.GlfwWindowFailed;
    defer glfw.glfwDestroyWindow(window);

    _ = common.vulkan.ensureDriverFiles(allocator) catch false;

    const instance = wgpu.Instance.create(null);
    defer instance.release();

    const surface = try common.surface.createSurfaceFromGlfw(instance, window);
    defer {
        surface.unconfigure();
        surface.release();
    }

    var adapter_options: wgpu.RequestAdapterOptions = .{
        .power_preference = .high_performance,
        .compatible_surface = surface,
    };
    var adapter_response = try instance.requestAdapterSync(io, allocator, &adapter_options);
    defer adapter_response.deinit(allocator);
    const adapter = try adapter_response.tryAdapter();
    defer adapter.release();

    var diagnostics = wgpu.diag.Diagnostics.init();
    var device_descriptor = wgpu.types.DeviceDescriptor{};
    device_descriptor.uncaptured_error_callback_info = diagnostics.uncapturedErrorCallbackInfo();
    device_descriptor.device_lost_callback_info = diagnostics.deviceLostCallbackInfo();

    var device_response = try instance.requestDeviceSync(io, allocator, adapter, &device_descriptor);
    defer device_response.deinit(allocator);
    const device = try device_response.tryDevice();
    defer device.release();
    const queue = device.getQueue();
    defer queue.release();

    // --- choose a swapchain format and configure it -----------------------
    const caps = try surface.getCapabilities(adapter);
    defer wgpu.handles.surfaceCapabilitiesFreeMembers(caps);
    if (caps.format_count == 0 or caps.present_mode_count == 0) return error.NoSurfaceSupport;

    var format: wgpu.TextureFormat = caps.formats[0];
    for (caps.formats[0..caps.format_count]) |candidate| {
        if (candidate == .bgra8_unorm or candidate == .rgba8_unorm) {
            format = candidate;
            break;
        }
    }

    var size_width: c_int = start_width;
    var size_height: c_int = start_height;
    glfw.glfwGetFramebufferSize(window, &size_width, &size_height);
    var width: u32 = @intCast(@max(size_width, 1));
    var height: u32 = @intCast(@max(size_height, 1));

    var config: wgpu.SurfaceConfiguration = .{
        .device = device,
        .format = format,
        .usage = .{ .render_attachment = true },
        .width = width,
        .height = height,
        .alpha_mode = .auto,
        .present_mode = .fifo,
    };
    const view_formats = [_]wgpu.TextureFormat{format};
    config.setViewFormats(&view_formats);
    surface.configure(&config);

    // --- a fullscreen triangle so the window shows something --------------
    var shader_descriptor = wgpu.ShaderModuleDescriptorWithShaderSourceWGSL{
        .code = wgpu.StringView.fromSlice(@embedFile("window.wgsl")),
    };
    const shader = device.createShaderModule(shader_descriptor.descriptor());
    defer shader.release();

    var fragment = wgpu.FragmentState{
        .module = shader,
        .entry_point = wgpu.StringView.fromSlice("fs_main"),
    };
    fragment.setTargets(&.{.{ .format = format, .write_mask = wgpu.ColorWriteMask_all }});

    const pipeline = device.createRenderPipeline(&wgpu.RenderPipelineDescriptor{
        .vertex = .{
            .module = shader,
            .entry_point = wgpu.StringView.fromSlice("vs_main"),
        },
        .primitive = .{ .topology = .triangle_list, .cull_mode = .none },
        .multisample = .{ .count = 1, .mask = 0xFFFF_FFFF },
        .fragment = &fragment,
    });
    defer pipeline.release();

    // --- render loop ------------------------------------------------------
    while (glfw.glfwWindowShouldClose(window) == 0) {
        glfw.glfwPollEvents();
        if (glfw.glfwGetKey(window, glfw.key_escape) == glfw.press) break;

        glfw.glfwGetFramebufferSize(window, &size_width, &size_height);
        const new_width: u32 = @intCast(@max(size_width, 1));
        const new_height: u32 = @intCast(@max(size_height, 1));
        if (new_width != width or new_height != height) {
            width = new_width;
            height = new_height;
            config.width = width;
            config.height = height;
            surface.configure(&config);
        }

        var surface_texture: wgpu.SurfaceTexture = .{};
        surface.getCurrentTexture(&surface_texture);
        if (surface_texture.status != .success_optimal and surface_texture.status != .success_suboptimal) {
            if (surface_texture.texture) |texture| texture.release();
            continue;
        }
        const view = surface_texture.texture.?.createView(null);
        defer {
            view.release();
            surface_texture.texture.?.release();
        }

        const encoder = device.createCommandEncoder(null);
        defer encoder.release();

        var pass_descriptor: wgpu.RenderPassDescriptor = .{};
        pass_descriptor.setColorAttachments(&.{.{
            .view = view,
            .depth_slice = wgpu.DEPTH_SLICE_UNDEFINED,
            .load_op = .clear,
            .store_op = .store,
            .clear_value = .{ .r = 0.02, .g = 0.03, .b = 0.06, .a = 1.0 },
        }});
        const pass = encoder.beginRenderPass(&pass_descriptor);
        pass.setPipeline(pipeline);
        pass.draw(3, 1, 0, 0);
        pass.end();
        pass.release();

        const command_buffer = encoder.finish(null);
        defer command_buffer.release();
        queue.submit(&.{command_buffer});
        _ = try surface.present();
    }
}
