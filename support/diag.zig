//! Hand-written diagnostics for the generated bindings.
//!
//! wgpu-native is fatal-by-default: with no callbacks installed, the first
//! uncaptured validation error panics, and a device loss panics too. Install
//! these callback infos in the `DeviceDescriptor` (and enable the log callback
//! before creating the instance) and failures become inspectable data instead.
//!
//! This module is not touched by codegen; it only uses the generated API.

const std = @import("std");
const c = @import("c_wgpu_native");
const types = @import("../src/types.zig");
const handles = @import("../src/handles.zig");
const callbacks = @import("../src/callbacks.zig");

/// Level for entries that originated from wgpu's log callback.
pub const Level = enum { off, @"error", warn, info, debug, trace };

/// Where a recorded message came from.
pub const Kind = enum { uncaptured, device_lost, log };

pub const Entry = struct {
    kind: Kind = .log,
    level: Level = .info,
    len: usize = 0,
    message: [Diagnostics.max_message]u8 = @splat(0),

    pub fn text(self: *const Entry) []const u8 {
        return self.message[0..self.len];
    }
};

/// A tiny spin lock: diagnostics callbacks can run on wgpu-owned threads and
/// Zig 0.17's std.Io.Mutex needs an Io, which callbacks do not have.
const SpinLock = struct {
    locked: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    fn lock(self: *SpinLock) void {
        while (self.locked.cmpxchgWeak(false, true, .acquire, .monotonic) != null) {
            std.atomic.spinLoopHint();
        }
    }

    fn unlock(self: *SpinLock) void {
        self.locked.store(false, .release);
    }
};

/// Bounded, thread-safe record of the most recent wgpu error/log messages.
///
/// The state is owned by the caller and must outlive the device: wgpu-native
/// stores the `userdata` pointers from the callback infos, so keep this in
/// stable memory (for example on the heap) rather than on a stack that is about
/// to be returned from.
pub const Diagnostics = struct {
    pub const max_entries = 32;
    pub const max_message = 512;

    mutex: SpinLock = .{},
    entries: [max_entries]Entry = std.mem.zeroes([max_entries]Entry),
    next: usize = 0,
    total: usize = 0,
    errors: u32 = 0,
    warnings: u32 = 0,
    overwritten: u32 = 0,
    lost: bool = false,
    lost_reason: types.DeviceLostReason = .@"undefined",

    pub fn init() Diagnostics {
        return .{};
    }

    /// Callback info for `DeviceDescriptor.uncaptured_error_callback_info`.
    pub fn uncapturedErrorCallbackInfo(self: *Diagnostics) types.UncapturedErrorCallbackInfo {
        return callbacks.uncapturedErrorCallback(
            Diagnostics,
            Diagnostics,
            self,
            self,
            onUncapturedError,
        );
    }

    /// Callback info for `DeviceDescriptor.device_lost_callback_info`.
    pub fn deviceLostCallbackInfo(self: *Diagnostics) types.DeviceLostCallbackInfo {
        return callbacks.deviceLostCallback(
            Diagnostics,
            Diagnostics,
            self,
            self,
            onDeviceLost,
        );
    }

    /// Install the wgpu log callback. Call this before creating the instance so
    /// instance creation warnings are recorded too.
    pub fn installLogCallback(self: *Diagnostics) void {
        handles.setLogCallback(logTrampoline, self);
    }

    /// Number of messages recorded, including overwritten ones.
    pub fn messageCount(self: *Diagnostics) usize {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.total;
    }

    pub fn errorCount(self: *Diagnostics) u32 {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.errors;
    }

    pub fn warningCount(self: *Diagnostics) u32 {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.warnings;
    }

    pub fn deviceLost(self: *Diagnostics) bool {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.lost;
    }

    pub fn lostReason(self: *Diagnostics) types.DeviceLostReason {
        self.mutex.lock();
        defer self.mutex.unlock();
        return self.lost_reason;
    }

    /// Copy the most recent message into `buffer` and return the copied slice.
    pub fn lastMessage(self: *Diagnostics, buffer: []u8) []const u8 {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.total == 0) return buffer[0..0];
        const index = (self.next + max_entries - 1) % max_entries;
        return copyEntry(&self.entries[index], buffer);
    }

    /// Copy the most recent error-level message into `buffer`.
    pub fn lastError(self: *Diagnostics, buffer: []u8) []const u8 {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.total == 0) return buffer[0..0];
        var i: usize = 0;
        const available = @min(self.total, max_entries);
        while (i < available) : (i += 1) {
            const index = (self.next + max_entries - 1 - i) % max_entries;
            const entry = &self.entries[index];
            if (entry.level == .@"error" or entry.kind == .device_lost) return copyEntry(entry, buffer);
        }
        return buffer[0..0];
    }

    /// Print every retained message to stderr, oldest first.
    pub fn dump(self: *Diagnostics) void {
        self.mutex.lock();
        defer self.mutex.unlock();
        if (self.total == 0) {
            std.debug.print("diag: no wgpu messages recorded\n", .{});
            return;
        }
        const available = @min(self.total, max_entries);
        const first = if (self.total > max_entries) self.next else 0;
        if (self.total > max_entries) {
            std.debug.print("diag: {d} earlier messages dropped\n", .{self.total - max_entries});
        }
        var i: usize = 0;
        while (i < available) : (i += 1) {
            const entry = &self.entries[(first + i) % max_entries];
            std.debug.print("diag[{d}] {s} {s}: {s}\n", .{
                i,
                @tagName(entry.kind),
                @tagName(entry.level),
                entry.text(),
            });
        }
    }

    fn copyEntry(entry: *const Entry, buffer: []u8) []const u8 {
        const len = @min(entry.len, buffer.len);
        @memcpy(buffer[0..len], entry.message[0..len]);
        return buffer[0..len];
    }

    fn record(self: *Diagnostics, kind: Kind, level: Level, message: []const u8) void {
        self.mutex.lock();
        defer self.mutex.unlock();

        if (self.total >= max_entries) self.overwritten += 1;

        const slot = &self.entries[self.next];
        const len = @min(message.len, max_message);
        @memcpy(slot.message[0..len], message[0..len]);
        slot.len = len;
        slot.kind = kind;
        slot.level = level;

        self.next = (self.next + 1) % max_entries;
        self.total += 1;
        switch (level) {
            .@"error" => self.errors += 1,
            .warn => self.warnings += 1,
            else => {},
        }
    }

    fn noteDeviceLost(self: *Diagnostics, reason: types.DeviceLostReason, message: []const u8) void {
        self.mutex.lock();
        self.lost = true;
        self.lost_reason = reason;
        self.mutex.unlock();
        self.record(.device_lost, .@"error", message);
    }
};

/// A pushed error scope. `end` pops it and returns the captured error, if any.
pub const ErrorScope = struct {
    device: *handles.Device,
    filter: types.ErrorFilter,

    pub fn begin(device: *handles.Device, filter: types.ErrorFilter) ErrorScope {
        device.pushErrorScope(filter);
        return .{ .device = device, .filter = filter };
    }

    pub fn end(self: *const ErrorScope, io: std.Io, allocator: std.mem.Allocator, timeout: std.Io.Timeout) !handles.PopErrorScopeResult {
        return self.device.popErrorScopeSync(io, allocator, timeout);
    }
};

/// Push an error scope for use with `ErrorScope.end` / `defer`.
pub fn scope(device: *handles.Device, filter: types.ErrorFilter) ErrorScope {
    return .begin(device, filter);
}

fn onUncapturedError(self: *Diagnostics, _: *Diagnostics, _: ?*handles.Device, err_type: types.ErrorType, message: []const u8) void {
    _ = err_type;
    self.record(.uncaptured, .@"error", message);
}

fn onDeviceLost(self: *Diagnostics, _: *Diagnostics, _: ?*handles.Device, reason: types.DeviceLostReason, message: []const u8) void {
    self.noteDeviceLost(reason, message);
}

fn logTrampoline(level: c.WGPULogLevel, message: c.WGPUStringView, userdata: ?*anyopaque) callconv(.c) void {
    const self: *Diagnostics = @ptrCast(@alignCast(userdata));
    const text = if (message.data) |data| data[0..message.length] else "";
    const mapped: Level = switch (level) {
        @as(c.WGPULogLevel, @intCast(c.WGPULogLevel_Error)) => .@"error",
        @as(c.WGPULogLevel, @intCast(c.WGPULogLevel_Warn)) => .warn,
        @as(c.WGPULogLevel, @intCast(c.WGPULogLevel_Info)) => .info,
        @as(c.WGPULogLevel, @intCast(c.WGPULogLevel_Debug)) => .debug,
        else => .trace,
    };
    self.record(.log, mapped, text);
}
