//! Point the Vulkan loader at the driver manifests this machine ships.
//!
//! NixOS puts Vulkan ICD manifests under `/run/opengl-driver/share/vulkan/icd.d`
//! while the loader's compiled-in search path points at `/usr/share/vulkan`.
//! wgpu-native dlopens the loader, so setting the standard override variables
//! before creating the instance is enough to make the Vulkan backend available.

const std = @import("std");

extern "c" fn access(path: [*:0]const u8, mode: c_int) c_int;
extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;
extern "c" fn getenv(name: [*:0]const u8) ?[*:0]u8;

const F_OK = 0;

const manifest_dirs = [_][]const u8{
    "/run/opengl-driver/share/vulkan/icd.d",
    "/usr/share/vulkan/icd.d",
    "/etc/vulkan/icd.d",
};

const manifest_names = [_][]const u8{
    "radeon_icd.x86_64.json",
    "intel_icd.x86_64.json",
    "lvp_icd.x86_64.json",
    "nvidia_icd.json",
};

/// Returns true when a Vulkan driver manifest was found (or was already set).
pub fn ensureDriverFiles(allocator: std.mem.Allocator) !bool {
    if (getenv("VK_DRIVER_FILES") != null or getenv("VK_ICD_FILENAMES") != null) return true;

    var joined: std.ArrayList(u8) = .empty;
    defer joined.deinit(allocator);

    for (manifest_dirs) |dir| {
        for (manifest_names) |name| {
            const path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ dir, name });
            defer allocator.free(path);
            const path_z = try allocator.dupeSentinel(u8, path, 0);
            defer allocator.free(path_z);
            if (access(path_z.ptr, F_OK) != 0) continue;
            if (joined.items.len != 0) try joined.append(allocator, ':');
            try joined.appendSlice(allocator, path);
        }
    }

    if (joined.items.len == 0) return false;

    const value = try allocator.dupeSentinel(u8, joined.items, 0);
    defer allocator.free(value);
    // VK_ICD_FILENAMES is the pre-1.3.207 name, VK_DRIVER_FILES the current one;
    // setting both keeps old and new loaders happy.
    _ = setenv("VK_ICD_FILENAMES", value.ptr, 1);
    _ = setenv("VK_DRIVER_FILES", value.ptr, 1);
    return true;
}
