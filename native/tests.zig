//! Portable tests for the standalone engine.
const std = @import("std");
const trig = @import("core/trig.zig");

test {
    _ = trig;
    _ = @import("catalog/archive.zig");
    _ = @import("core/track.zig");
    _ = @import("core/random.zig");
    _ = @import("core/probe.zig");
    _ = @import("assets/resolve.zig");
    _ = @import("assets/modifiers.zig");
    _ = @import("assets/rules.zig");
    _ = @import("assets/knowledge.zig");
    _ = @import("catalog/types/map_features.zig");
    _ = @import("ingest/abilities.zig");
    _ = @import("replay/calibration.zig");
    _ = @import("towers/temple.zig");
    _ = @import("ingest/impact.zig");
    _ = @import("offline/round_program.zig");
    _ = @import("offline/raster.zig");
    _ = @import("sim/behavior_test.zig");
    _ = @import("replay/evidence.zig");
    _ = @import("economy/economy.zig");
    _ = @import("combat/damage.zig");
    _ = @import("towers/variants.zig");
    _ = @import("towers/weapon.zig");
    _ = @import("towers/deployment.zig");
    _ = @import("bloons/status.zig");
    _ = @import("combat/grid.zig");
    _ = @import("combat/flight.zig");
}

fn bits(x: f32) u32 {
    return @bitCast(x);
}

test "track rounding and signed axes are independent of the host math library" {
    // These three inputs differ by one ULP from rounding double-precision trig.
    try std.testing.expectEqual(0x3f182ab8, bits(trig.sincos(0.6365216).sin));
    try std.testing.expectEqual(0x3f3d9600, bits(trig.sincos(0.736878).cos));
    try std.testing.expectEqual(0x38cf54b6, bits(trig.atan2f(1, 10115)));
    try std.testing.expectEqual(0x80000000, bits(trig.sincos(-0.0).sin));
    try std.testing.expectEqual(0xc0490fdb, bits(trig.atan2f(-0.0, -0.0)));
    try std.testing.expectEqual(0x3f24bc7d, bits(trig.atan2f(3, 4)));
    // Very large arguments near a quadrant midpoint and a rounding tie.
    try std.testing.expectEqual(0xbf3504f2, bits(trig.sincos(587817152).cos));
    try std.testing.expectEqual(0xbeed5ac6, bits(trig.sincos(@bitCast(@as(u32, 0x73daadec))).cos));
    const large = trig.sincos(std.math.floatMax(f32));
    try std.testing.expectEqual(0xbf0599b3, bits(large.sin));
    try std.testing.expectEqual(0x3f5a5f96, bits(large.cos));
}

const Ucrt = struct {
    extern "kernel32" fn LoadLibraryA(name: [*:0]const u8) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn GetProcAddress(module: *anyopaque, name: [*:0]const u8) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn FreeLibrary(module: *anyopaque) callconv(.winapi) i32;

    sinf: *const fn (f32) callconv(.c) f32,
    cosf: *const fn (f32) callconv(.c) f32,
    atan2f: *const fn (f32, f32) callconv(.c) f32,

    fn compare(ucrt: Ucrt, y: f32, x: f32) !void {
        errdefer std.debug.print("UCRT comparison at y=0x{x}, x=0x{x}\n", .{ bits(y), bits(x) });
        const pair = trig.sincos(y);
        try std.testing.expectEqual(bits(ucrt.sinf(y)), bits(pair.sin));
        try std.testing.expectEqual(bits(ucrt.cosf(y)), bits(pair.cos));
        try std.testing.expectEqual(bits(ucrt.atan2f(y, x)), bits(trig.atan2f(y, x)));
    }
};

test "track trigonometry agrees bit for bit with Windows x64 UCRT" {
    const builtin = @import("builtin");
    if (builtin.os.tag != .windows or builtin.cpu.arch != .x86_64) return error.SkipZigTest;
    // Resolve the DLL exports directly so LLVM cannot fold sinf/cosf into builtins.
    const dll = Ucrt.LoadLibraryA("ucrtbase.dll") orelse return error.MissingUcrt;
    defer _ = Ucrt.FreeLibrary(dll);
    var ucrt: Ucrt = undefined;
    inline for (@typeInfo(Ucrt).@"struct".field_names) |name|
        @field(ucrt, name) = @ptrCast(Ucrt.GetProcAddress(dll, name) orelse return error.MissingUcrtExport);
    const math = std.math;
    const edges = [_]f32{
        0, math.floatTrueMin(f32), math.floatMin(f32), 0x1p-13,            0x1p-7,        1.0 / 16.0,
        1, 16779436,               3373259520,         math.floatMax(f32), math.inf(f32), math.nan(f32),
    };
    for (edges) |y| for (edges) |x| {
        try ucrt.compare(y, x);
        try ucrt.compare(y, -x);
        try ucrt.compare(-y, x);
        try ucrt.compare(-y, -x);
    };
    for (0..33) |i| {
        const a = (@as(f32, @floatFromInt(i)) - 16) * (math.pi / 4.0);
        try ucrt.compare(a, 1);
        try ucrt.compare(math.nextAfter(f32, a, -math.inf(f32)), -1);
        try ucrt.compare(math.nextAfter(f32, a, math.inf(f32)), -1);
    }
    var prng = std.Random.DefaultPrng.init(0x27219645);
    const random = prng.random();
    for (0..1_000_000) |i| {
        const t = @as(f32, @floatFromInt(i)) / 500_000 - 1;
        const x = random.float(f32) * 2 - 1;
        try ucrt.compare(t * (2.0 * math.pi), x);
        try ucrt.compare(t * 720 * @import("core/track.zig").radians, -x);
        try ucrt.compare(@bitCast(random.int(u32)), @bitCast(random.int(u32)));
    }
}
