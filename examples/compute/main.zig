//! Headless compute example: double four u32 values on the GPU.
//!
//! This is the smallest complete z-wgpu-native program: instance, adapter,
//! device, shader, pipeline, bind group, dispatch, readback. Everything
//! asynchronous goes through the generated `std.Io` sync wrappers.
//!
//! Run with:
//!   zig build example-compute -Dwgpu=lib/libwgpu_native.a

const std = @import("std");
const wgpu = @import("z_wgpu_native");
const common = @import("examples_common");

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const io = init.io;

    _ = common.vulkan.ensureDriverFiles(allocator) catch false;

    const instance = wgpu.Instance.create(null);
    defer instance.release();

    var adapter_response = try instance.requestAdapterSync(io, allocator, null);
    defer adapter_response.deinit(allocator);
    const adapter = adapter_response.tryAdapter() catch |err| {
        std.log.err("no adapter available: {s} (is a Vulkan/GL driver installed?)", .{@errorName(err)});
        return err;
    };
    defer adapter.release();

    // Install diagnostics before the device request so wgpu errors are recorded
    // instead of panicking.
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

    const input = [_]u32{ 1, 2, 3, 4 };
    const byte_size: u64 = @sizeOf(@TypeOf(input));

    const storage = device.createBuffer(&wgpu.BufferDescriptor{
        .usage = .{ .storage = true, .copy_src = true, .copy_dst = true },
        .size = byte_size,
    }) orelse return error.NoBuffer;
    defer storage.release();

    const staging = device.createBuffer(&wgpu.BufferDescriptor{
        .usage = .{ .map_read = true, .copy_dst = true },
        .size = byte_size,
    }) orelse return error.NoBuffer;
    defer staging.release();

    queue.writeBuffer(storage, 0, &input, byte_size);

    var shader_descriptor = wgpu.ShaderModuleDescriptorWithShaderSourceWGSL{
        .code = wgpu.StringView.fromSlice(@embedFile("compute.wgsl")),
    };
    const shader = device.createShaderModule(shader_descriptor.descriptor());
    defer shader.release();

    const pipeline = device.createComputePipeline(&wgpu.ComputePipelineDescriptor{
        .compute = .{
            .module = shader,
            .entry_point = wgpu.StringView.fromSlice("main"),
        },
    });
    defer pipeline.release();

    const layout = pipeline.getBindGroupLayout(0);
    defer layout.release();

    var bind_group_descriptor: wgpu.BindGroupDescriptor = .{ .layout = layout };
    bind_group_descriptor.setEntries(&.{.{
        .binding = 0,
        .buffer = storage,
        .offset = 0,
        .size = byte_size,
    }});
    const bind_group = device.createBindGroup(&bind_group_descriptor);
    defer bind_group.release();

    const encoder = device.createCommandEncoder(null);
    defer encoder.release();
    const pass = encoder.beginComputePass(null);
    pass.setPipeline(pipeline);
    pass.setBindGroup(0, bind_group, &.{});
    pass.dispatchWorkgroups(@intCast(input.len), 1, 1);
    pass.end();
    pass.release();

    encoder.copyBufferToBuffer(storage, 0, staging, 0, byte_size);
    const command_buffer = encoder.finish(null);
    defer command_buffer.release();
    queue.submit(&.{command_buffer});

    // Sync wrapper: block until the submitted work is done on the GPU.
    var done = try queue.onSubmittedWorkDoneSync(io, allocator, device, .none);
    defer done.deinit(allocator);
    try done.tryOnSubmittedWorkDone();

    // Sync wrapper: map the staging buffer for reading.
    var mapped = try staging.mapSync(io, allocator, device, .{ .read = true }, 0, byte_size, .none);
    defer mapped.deinit(allocator);
    try mapped.tryMap();

    const raw = staging.getMappedRange(0, byte_size) orelse return error.NotMapped;
    const result: []const u32 = @as([*]const u32, @alignCast(@ptrCast(raw)))[0..input.len];
    staging.unmap();

    std.debug.print("input:  {any}\n", .{input});
    std.debug.print("output: {any}\n", .{result});

    for (result, 0..) |value, index| {
        const expected = input[index] * 2;
        if (value != expected) {
            std.debug.print("expected {d} at index {d}, got {d}\n", .{ expected, index, value });
            return error.WrongResult;
        }
    }
    std.debug.print("PASS\n", .{});
}
