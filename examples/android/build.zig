const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{
        .default_target = .{
            .cpu_arch = .aarch64,
            .os_tag = .linux,
            .abi = .android,
            // Dynamic Android object code needs API 29 or newer to link without
            // a bionic sysroot. Lower API levels ask for a sysroot even when the
            // object links no libc. The API level only affects the build; the
            // device's own linker loads the result, so it still runs on older
            // Android as long as it does not reference post-device libc symbols.
            .android_api_level = 29,
        },
    });
    const optimize = b.standardOptimizeOption(.{});

    const wgpu_path = b.option(
        []const u8,
        "wgpu",
        "Path to the prebuilt aarch64-linux-android libwgpu_native.a",
    ) orelse "lib/libwgpu_native.a";

    const dep = b.dependency("z_wgpu_native", .{
        .target = target,
        .optimize = optimize,
    });

    const mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    mod.strip = true;
    mod.addImport("z_wgpu_native", dep.module("z_wgpu_native"));

    const wgpu_lib: std.Build.LazyPath = if (std.fs.path.isAbsolute(wgpu_path))
        .{ .cwd_relative = wgpu_path }
    else
        b.path(wgpu_path);
    mod.addObjectFile(wgpu_lib);

    // Link against bionic/libandroid/liblog to give the undefined symbols their
    // `@LIBC` versions and DT_NEEDED entries. Without that, Android's linker
    // refuses to bind unversioned references (`environ`, `dlopen`, ...) at load
    // time. The libs come from the target device (see build-apk.sh) or from an
    // NDK sysroot (`-Dandroid-libs=...`).
    const android_libs = b.option(
        []const u8,
        "android-libs",
        "Directory with bionic system libs (libc.so, libandroid.so, ...)",
    ) orelse "lib/system-libs";
    const lib_names = [_][]const u8{
        "libc.so",       "libdl.so",  "libm.so",
        "libandroid.so", "liblog.so", "libunwind.so",
    };
    for (lib_names) |name| {
        const path = std.fs.path.join(b.allocator, &.{ android_libs, name }) catch
            @panic("OOM");
        mod.addObjectFile(if (std.fs.path.isAbsolute(path))
            .{ .cwd_relative = path }
        else
            b.path(path));
    }

    const lib = b.addLibrary(.{
        .name = "panel",
        .linkage = .dynamic,
        .root_module = mod,
    });
    b.installArtifact(lib);
}
