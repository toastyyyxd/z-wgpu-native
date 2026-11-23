//! Hand-written capability helpers for the generated bindings.
//!
//! WebGPU exposes features and limits through plain enums/structs; these helpers
//! turn "will this device do what I need?" into a check before requesting a
//! device, instead of a validation error later.

const std = @import("std");
const types = @import("../src/types.zig");
const handles = @import("../src/handles.zig");

/// A limit the adapter cannot satisfy, with both values for a useful message.
pub const LimitViolation = struct {
    field: []const u8,
    requested: u64,
    supported: u64,
};

/// True when `adapter_or_device` supports every listed feature. Takes `anytype`
/// because both `Adapter` and `Device` expose `hasFeature`.
pub fn supportsFeatures(adapter_or_device: anytype, features: []const types.FeatureName) bool {
    for (features) |feature| {
        if (!adapter_or_device.hasFeature(feature)) return false;
    }
    return true;
}

/// The first listed feature the device lacks, or null when all are supported.
pub fn missingFeature(adapter_or_device: anytype, features: []const types.FeatureName) ?types.FeatureName {
    for (features) |feature| {
        if (!adapter_or_device.hasFeature(feature)) return feature;
    }
    return null;
}

/// Compare a sparse requirement against the supported limits. A zero field means
/// "not required", so a partially initialized `types.Limits` literal works.
/// Returns the first violation, or null when everything fits.
pub fn checkLimits(requested: types.Limits, supported: types.Limits) ?LimitViolation {
    const struct_info = @typeInfo(types.Limits).@"struct";
    inline for (struct_info.field_names, struct_info.field_types) |field_name, FieldType| {
        if (comptime std.mem.eql(u8, field_name, "next_in_chain")) continue;
        switch (@typeInfo(FieldType)) {
            .int => {
                const want: u64 = @intCast(@field(requested, field_name));
                const have: u64 = @intCast(@field(supported, field_name));
                if (want != 0 and want > have) {
                    return .{ .field = field_name, .requested = want, .supported = have };
                }
            },
            else => {},
        }
    }
    return null;
}

/// `checkLimits` as an error union, for call sites that only need pass/fail.
pub fn requireLimits(requested: types.Limits, supported: types.Limits) error{LimitExceeded}!void {
    if (checkLimits(requested, supported) != null) return error.LimitExceeded;
}

/// A supported-feature entry. wgpu-native deliberately mixes
/// `WGPUFeatureName` and `WGPUNativeFeature` values in one list, so the raw
/// value must be classified before it is treated as `types.FeatureName`.
pub const Feature = union(enum) {
    core: types.FeatureName,
    native: types.NativeFeature,
};

/// Raw feature values from `SupportedFeatures`. Valid until the caller frees
/// the struct with `freeSupportedFeatures`.
pub fn featureValues(supported: *const types.SupportedFeatures) []const u32 {
    if (supported.feature_count == 0) return &.{};
    const values: [*]const u32 = @ptrCast(supported.features);
    return values[0..supported.feature_count];
}

/// Classify a raw feature value as a core `WGPUFeatureName` or a
/// `WGPUNativeFeature`; null for values this bindings revision does not know.
pub fn classifyFeature(value: u32) ?Feature {
    if (std.enums.fromInt(types.FeatureName, value)) |core| {
        return .{ .core = core };
    }
    if (std.enums.fromInt(types.NativeFeature, value)) |native| {
        return .{ .native = native };
    }
    return null;
}

/// Release the list returned by `Adapter.getFeatures` / `Device.getFeatures`.
pub fn freeSupportedFeatures(supported: types.SupportedFeatures) void {
    handles.supportedFeaturesFreeMembers(supported);
}
