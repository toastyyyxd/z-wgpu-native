//! Offscreen render example: draw a fullscreen gradient/triangle to a texture,
//! read it back, and write `example-out.png`.
//!
//! This is the recipe for headless rendering: render to an `rgba8unorm` texture,
//! copy to a buffer with 256-byte aligned rows, `mapSync`, strip the row padding,
//! then write the pixels out. The PNG encoder is in `examples/common/png.zig`.
//!
//! Run with:
//!   zig build example-offscreen -Dwgpu=lib/libwgpu_native.a

const std = @import("std");
const wgpu = @import("z_wgpu_native");
const common = @import("examples_common");

const width = 640;
const height = 360;

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const io = init.io;

    _ = common.vulkan.ensureDriverFiles(allocator) catch false;

    const instance = wgpu.Instance.create(null);
    defer instance.release();

    var adapter_response = try instance.requestAdapterSync(io, allocator, null);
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

    // --- texture the frame renders into -----------------------------------
    const texture = device.createTexture(&wgpu.TextureDescriptor{
        .usage = .{ .render_attachment = true, .copy_src = true },
        .dimension = ._2d,
        .size = .{ .width = width, .height = height, .depth_or_array_layers = 1 },
        .format = .rgba8_unorm,
        .mip_level_count = 1,
        .sample_count = 1,
    });
    defer texture.release();
    const view = texture.createView(null);
    defer view.release();

    // --- fullscreen triangle pipeline -------------------------------------
    var shader_descriptor = wgpu.ShaderModuleDescriptorWithShaderSourceWGSL{
        .code = wgpu.StringView.fromSlice(@embedFile("offscreen.wgsl")),
    };
    const shader = device.createShaderModule(shader_descriptor.descriptor());
    defer shader.release();

    var fragment = wgpu.FragmentState{
        .module = shader,
        .entry_point = wgpu.StringView.fromSlice("fs_main"),
    };
    fragment.setTargets(&.{.{ .format = .rgba8_unorm, .write_mask = wgpu.ColorWriteMask_all }});

    const pipeline = device.createRenderPipeline(&wgpu.RenderPipelineDescriptor{
        .layout = null,
        .vertex = .{
            .module = shader,
            .entry_point = wgpu.StringView.fromSlice("vs_main"),
        },
        .primitive = .{ .topology = .triangle_list, .cull_mode = .none },
        .multisample = .{ .count = 1, .mask = 0xFFFF_FFFF },
        .fragment = &fragment,
    });
    defer pipeline.release();

    // --- render -----------------------------------------------------------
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

    // --- readback ---------------------------------------------------------
    const unpadded_bytes_per_row: u32 = width * 4;
    const bytes_per_row = std.mem.alignForward(u32, unpadded_bytes_per_row, 256);
    const readback_size: u64 = @as(u64, bytes_per_row) * height;

    const readback = device.createBuffer(&wgpu.BufferDescriptor{
        .usage = .{ .map_read = true, .copy_dst = true },
        .size = readback_size,
    }) orelse return error.NoBuffer;
    defer readback.release();

    encoder.copyTextureToBuffer(
        &.{ .texture = texture },
        &.{
            .layout = .{ .bytes_per_row = bytes_per_row, .rows_per_image = height },
            .buffer = readback,
        },
        &.{ .width = width, .height = height, .depth_or_array_layers = 1 },
    );
    const command_buffer = encoder.finish(null);
    defer command_buffer.release();
    queue.submit(&.{command_buffer});

    var mapped = try readback.mapSync(io, allocator, device, .{ .read = true }, 0, readback_size, .none);
    defer mapped.deinit(allocator);
    try mapped.tryMap();

    const raw = readback.getMappedRange(0, readback_size) orelse return error.NotMapped;
    const source: [*]const u8 = @ptrCast(raw);

    // Drop the row padding into a tightly packed RGBA buffer.
    const pixels = try allocator.alloc(u8, @as(usize, width) * height * 4);
    defer allocator.free(pixels);
    for (0..height) |y| {
        const dst = y * @as(usize, unpadded_bytes_per_row);
        const src = y * @as(usize, bytes_per_row);
        @memcpy(pixels[dst..][0..unpadded_bytes_per_row], source[src..][0..unpadded_bytes_per_row]);
    }
    readback.unmap();

    const encoded = try common.png.encodeRgba(allocator, width, height, pixels);
    defer allocator.free(encoded);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = "example-out.png", .data = encoded });

    std.debug.print("wrote example-out.png ({d}x{d}, {d} bytes)\n", .{ width, height, encoded.len });
}
