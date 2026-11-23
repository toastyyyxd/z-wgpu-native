//! Minimal PNG encoder (8-bit RGBA, no filtering), shared by the examples.
//!
//! The IDAT stream is a zlib container produced by `std.compress.flate`, so the
//! only codec involved is the one already in the Zig standard library.

const std = @import("std");
const flate = std.compress.flate;

const signature = "\x89PNG\r\n\x1a\n";

/// Encode a tightly packed RGBA8 image (`width * height * 4` bytes) into a PNG.
/// The returned slice is owned by the caller.
pub fn encodeRgba(allocator: std.mem.Allocator, width: u32, height: u32, rgba: []const u8) ![]u8 {
    std.debug.assert(rgba.len == @as(usize, width) * height * 4);

    const stride: usize = @as(usize, width) * 4;
    const raw_len = (stride + 1) * height;

    const raw = try allocator.alloc(u8, raw_len);
    defer allocator.free(raw);

    for (0..height) |y| {
        const row = y * (stride + 1);
        raw[row] = 0; // filter type: None
        @memcpy(raw[row + 1 ..][0..stride], rgba[y * stride ..][0..stride]);
    }

    // zlib-compress the filtered scanlines.
    var compressed: std.Io.Writer.Allocating = try .initCapacity(allocator, 1 << 16);
    defer compressed.deinit();

    var history: [flate.max_window_len]u8 = undefined;
    var compressor = try flate.Compress.init(&compressed.writer, &history, .zlib, .level_1);
    try compressor.writer.writeAll(raw);
    try compressor.finish();

    const idat = compressed.written();

    var out: std.Io.Writer.Allocating = try .initCapacity(allocator, idat.len + 128);
    errdefer out.deinit();

    try out.writer.writeAll(signature);

    var ihdr: [13]u8 = undefined;
    writeIntBig(u32, &ihdr, 0, width);
    writeIntBig(u32, &ihdr, 4, height);
    ihdr[8] = 8; // bit depth
    ihdr[9] = 6; // colour type: RGBA
    ihdr[10] = 0; // compression
    ihdr[11] = 0; // filter
    ihdr[12] = 0; // interlace
    try writeChunk(&out.writer, "IHDR", &ihdr);
    try writeChunk(&out.writer, "IDAT", idat);
    try writeChunk(&out.writer, "IEND", "");

    return out.toOwnedSlice();
}

fn writeChunk(writer: *std.Io.Writer, kind: *const [4]u8, data: []const u8) !void {
    var len: [4]u8 = undefined;
    writeIntBig(u32, &len, 0, @intCast(data.len));
    try writer.writeAll(&len);
    try writer.writeAll(kind);
    try writer.writeAll(data);

    var crc = std.hash.Crc32.init();
    crc.update(kind);
    crc.update(data);
    var sum: [4]u8 = undefined;
    writeIntBig(u32, &sum, 0, crc.final());
    try writer.writeAll(&sum);
}

fn writeIntBig(comptime T: type, dst: []u8, offset: usize, value: T) void {
    const v = std.mem.nativeToBig(T, @intCast(value));
    @memcpy(dst[offset..][0..@sizeOf(T)], std.mem.asBytes(&v));
}
