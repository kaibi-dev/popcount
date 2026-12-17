//! Binary32 track math matching the Windows x64 UCRT FMA path.
//! The intermediate precision, polynomial degree and rounding order matter.
const std = @import("std");
const math = std.math;

fn quiet(x: f32) f32 {
    return @bitCast(@as(u32, @bitCast(x)) | 0x00400000);
}

const Reduced = struct { quadrant: u2, angle: f64 };

fn reduce(x: f64) Reduced {
    if (x <= @as(f32, math.pi / 4.0)) return .{ .quadrant = 0, .angle = x };
    // UCRT cosf keeps this reduction up to the binary32 value of pi * 2^30.
    if (x < 0x1.921fb6p31) {
        // Split pi/2 so subtraction preserves small offsets near the axes.
        const n = @trunc(@mulAdd(f64, x, 2.0 / math.pi, 0.5));
        return .{
            .quadrant = @truncate(@as(u32, @intFromFloat(n))),
            .angle = @mulAdd(f64, -n, 0x1.921fb544p0, x) - n * 6.07710050650619225e-11,
        };
    }

    // Payne-Hanek reduction. Keep two quadrant bits and 126 fraction bits
    // of x * 2/pi, then center the fraction on the nearest quadrant.
    const two_over_pi: u256 = 0xa2f9836e4e441529_fc2757d1f534ddc0_db6295993c439041_fe5163abdebbc561;
    const bits: u32 = @bitCast(@as(f32, @floatCast(x)));
    const shift: u8 = @intCast(256 + 23 + 127 - 126 - (bits >> 23));
    const scale: u128 = @truncate(two_over_pi >> shift);
    const product = scale *% ((bits & 0x7fffff) | 0x800000);
    const fraction: i126 = @bitCast(@as(u126, @truncate(product)));
    // Keep the residual of both the fraction and pi/2 for the final rounding.
    const hi: f64 = @floatFromInt(fraction);
    const lo: f64 = @floatFromInt(fraction - @as(i128, @intFromFloat(hi)));
    const tail = lo * (math.pi * 0x1p-127) + hi * (6.123233995736766e-17 * 0x1p-126);
    return .{
        .quadrant = @truncate((product +% (1 << 125)) >> 126),
        .angle = @mulAdd(f64, hi, math.pi * 0x1p-127, tail),
    };
}

const Pair = struct { sin: f32, cos: f32 };

pub fn sincos(angle: f32) Pair {
    const x: f64 = @abs(angle);
    if (!math.isFinite(angle)) {
        const nan = if (math.isNan(angle)) quiet(angle) else -math.nan(f32);
        return .{ .sin = nan, .cos = nan };
    }
    if (x < 0x1p-13) return .{ .sin = angle, .cos = 1 };
    if (x < 0x1p-7) {
        const a: f64 = angle;
        return .{
            .sin = @floatCast(@mulAdd(f64, a * a * a, -1.0 / 6.0, a)),
            .cos = @floatCast(1 - 0.5 * a * a),
        };
    }
    const r = reduce(x);
    const a = r.angle;
    const z = a * a;
    var s = @mulAdd(f64, z, 1.0 / 362880.0, -1.0 / 5040.0);
    s = @mulAdd(f64, z, s, 1.0 / 120.0);
    s = @mulAdd(f64, z, s, -1.0 / 6.0);
    s = @mulAdd(f64, a * z, s, a);
    var c = @mulAdd(f64, z, -2.75573192239858883e-7, 2.48015873015872982e-5);
    c = @mulAdd(f64, z, c, -0.00138888888888888873);
    c = @mulAdd(f64, z, c, 1.0 / 24.0);
    c = @mulAdd(f64, z * z, c, 1 - 0.5 * z);
    if (r.quadrant & 1 != 0) std.mem.swap(f64, &s, &c);
    if (r.quadrant >= 2) s = -s;
    if (r.quadrant == 1 or r.quadrant == 2) c = -c;
    return .{ .sin = @floatCast(if (math.signbit(angle)) -s else s), .cos = @floatCast(c) };
}

// Each anchor atan(i/256) is truncated toward zero to binary64.
const anchors = blk: {
    @setEvalBranchQuota(20000);
    var table: [241]f64 = undefined;
    for (&table, 16..) |*entry, i| {
        const exact = math.atan(@as(f128, @floatFromInt(i)) / 256.0);
        const nearest: f64 = @floatCast(exact);
        entry.* = if (nearest > exact) math.nextAfter(f64, nearest, 0) else nearest;
    }
    break :blk table;
};

fn acute(y: f64, x: f64) f64 {
    const t = y / x;
    if (t < 0.0001) return t;
    if (t <= 1.0 / 16.0) {
        const z = t * t;
        const p = @mulAdd(f64, -z, 0.142857135618071701, 0.199999999993932226);
        return @mulAdd(f64, -z * t, @mulAdd(f64, -z, p, 0.333333333333331705), t);
    }
    // atan(y/x) = atan(k/256) + atan((256y - kx)/(256x + ky)).
    const k = @trunc(t * 256 + 0.5);
    const d = (256 * y - k * x) / (256 * x + k * y);
    const base = anchors[@as(usize, @intFromFloat(k)) - 16];
    return @mulAdd(f64, d * d * d, -0.333333333332240966, base + d);
}

fn exponent(x: f64) i32 {
    return @intCast(@as(u64, @bitCast(x)) >> 52);
}

pub fn atan2f(y: f32, x: f32) f32 {
    if (math.isNan(x)) return quiet(x);
    if (math.isNan(y)) return quiet(y);
    const ax: f64 = @abs(x);
    const ay: f64 = @abs(y);
    if (y == 0) return if (math.signbit(x)) math.copysign(@as(f32, math.pi), y) else y;
    if (x == 0) return math.copysign(@as(f32, math.pi / 2.0), y);
    // UCRT skips the polynomial when the exponent gap exceeds 13.
    if (x > 0 and exponent(ay) - exponent(ax) < -13) return @floatCast(@as(f64, y) / ax);
    var a: f64 = if (ay == ax) math.pi / 4.0 else if (ay > ax) math.pi / 2.0 - acute(ax, ay) else acute(ay, ax);
    if (x < 0) a = math.pi - a;
    return math.copysign(@as(f32, @floatCast(a)), y);
}
