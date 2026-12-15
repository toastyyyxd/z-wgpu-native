#!/usr/bin/env bash
# Fresh-consumer smoke test: package the checkout with `git archive` (the same
# file set a release archive has), fetch it into a throwaway project with
# `zig fetch`, and build a program that uses the public API.
#
# This catches missing `.paths` entries, broken module graphs, and build.zig
# regressions that a checkout build would not see.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$repo_root"

zig="${ZIG:-zig}"
command -v "$zig" >/dev/null 2>&1 || {
    echo "error: zig not found (set ZIG=...)" >&2
    exit 1
}

work="$(mktemp -d)"
archive="$(mktemp -t z-wgpu-native-pkg-XXXXXX.tar.gz)"
trap 'rm -rf "$work" "$archive"' EXIT
mkdir -p "$work/src"

git archive --format=tar.gz --prefix=z-wgpu-native/ HEAD >"$archive"

cat >"$work/build.zig" <<'EOF'
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const dep = b.dependency("z_wgpu_native", .{ .target = target, .optimize = optimize });
    const mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    mod.addImport("z_wgpu_native", dep.module("z_wgpu_native"));
    const exe = b.addExecutable(.{ .name = "consumer", .root_module = mod });
    b.installArtifact(exe);
}
EOF

cat >"$work/src/main.zig" <<'EOF'
const std = @import("std");
const wgpu = @import("z_wgpu_native");

pub fn main() void {
    const required: wgpu.types.Limits = .{ .max_buffer_size = 1024 };
    const supported: wgpu.types.Limits = .{ .max_buffer_size = 4096 };
    if (wgpu.caps.checkLimits(required, supported) != null) @panic("limit check failed");

    var diagnostics = wgpu.diag.Diagnostics.init();
    _ = &diagnostics;

    std.debug.print("consumer ok: {s}, {s}\n", .{
        @tagName(wgpu.types.FeatureName.timestamp_query),
        @typeName(wgpu.handles.Device),
    });
}
EOF

cat >"$work/build.zig.zon" <<'EOF'
.{
    .name = .consumer,
    .version = "0.0.0",
    .fingerprint = 0x0,
    .paths = .{ "build.zig", "build.zig.zon", "src" },
}
EOF

cd "$work"

# Zig prints the expected fingerprint for a new package; take it and rewrite the
# manifest, then do the real fetch/build.
fingerprint="$("$zig" build 2>&1 | sed -n 's/.*use this value: \(0x[0-9a-f]*\).*/\1/p' | head -n 1 || true)"
if [ -z "$fingerprint" ]; then
    echo "error: could not derive a package fingerprint; build output was:" >&2
    "$zig" build 2>&1 | head -n 20 >&2 || true
    exit 1
fi
sed -i "s/0x0/$fingerprint/" build.zig.zon

"$zig" fetch --save "$archive"
"$zig" build
./zig-out/bin/consumer
