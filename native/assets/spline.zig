//! CurvedLineNodes and BezierLineNodes generate world coordinates before
//! projection. Keep each operation single precision, including the knot solve.
const std = @import("std");
const src = @import("source.zig");
const routes = @import("../ingest/routes.zig");
const Vec = @import("../core/track.zig").Vec;
const Allocator = std.mem.Allocator;
pub const XYZ = [3]f32;
pub const Point = struct { xyz: XYZ, effect: Effect = .{} };

pub const Effect = struct {
    id: src.Text = "",
    scale: f32 = 1,
    moab_scale: f32 = 1,
    immune: bool = false,
    moab_immune: bool = false,
    speed: f32 = 1,
    no_target: bool = false,

    pub fn empty(e: Effect) bool {
        return e.id.len == 0 and e.scale == 1 and e.moab_scale == 1 and !e.immune and !e.moab_immune and e.speed == 1 and !e.no_target;
    }
    pub fn tuple(e: Effect) struct { src.Text, f32, f32, bool, bool, f32, bool } {
        return .{ e.id, e.scale, e.moab_scale, e.immune, e.moab_immune, e.speed, e.no_target };
    }
    pub fn jsonStringify(e: Effect, w: *std.json.Stringify) !void {
        try w.write(e.tuple());
    }

    fn between(a: Effect, b: Effect, t: f32) Effect {
        return .{ .id = if (src.eq(a.id, b.id)) a.id else "", .scale = lerp(a.scale, b.scale, t), .moab_scale = lerp(a.moab_scale, b.moab_scale, t), .immune = a.immune and b.immune, .moab_immune = a.moab_immune and b.moab_immune, .speed = lerp(a.speed, b.speed, t), .no_target = a.no_target and b.no_target };
    }
};
fn lerp(a: f32, b: f32, t: f32) f32 {
    return a * (1 - t) + b * t;
}

// CubicSpline.Fit solves a tridiagonal system for endpoint derivatives.
// The X and Z columns share the same matrix.
fn derivatives(a: Allocator, knots: []const f32, values: []const Vec) ![]const Vec {
    const c = try a.alloc(f32, knots.len);
    const d = try a.alloc(Vec, knots.len);
    var lower: f32 = 0;
    var slope = Vec{};
    for (0..knots.len) |i| {
        const last = i + 1 == knots.len;
        const span = if (last) @as(f32, 1) else knots[i + 1] - knots[i];
        if (span <= 0) return error.NonIncreasingKnots;
        const upper = if (last) 0 else 1 / span;
        const delta = if (last) Vec{} else values[i + 1].sub(values[i]);
        const square = span * span;
        const next = Vec{ .x = delta.x / square, .y = delta.y / square };
        const rhs = if (i == 0) Vec{ .x = 3 * delta.x / square, .y = 3 * delta.y / square } else slope.add(next).scaled(3).sub(d[i - 1].scaled(lower));
        const divisor = 2 * (lower + upper) - if (i == 0) 0 else c[i - 1] * lower;
        c[i] = upper / divisor;
        d[i] = .{ .x = rhs.x / divisor, .y = rhs.y / divisor };
        lower = upper;
        slope = next;
    }
    var i = knots.len - 1;
    while (i > 0) {
        i -= 1;
        d[i] = d[i].sub(d[i + 1].scaled(c[i]));
    }
    return d;
}

pub fn curve(a: Allocator, points: []const Point, density: u32) ![]const Point {
    if (density == 0 or density > 10000) return error.InvalidSampleDensity;
    const flat = try a.alloc(Vec, points.len);
    for (points, flat) |p, *v| v.* = .{ .x = p.xyz[0], .y = p.xyz[2] };
    const knots = try routes.distances(a, flat, &.{}, &.{});
    const length = knots[knots.len - 1];
    const size = length / 100 * @as(f32, @floatFromInt(density));
    if (!(size >= 2 and size < 100001)) return error.InvalidSplineCount;
    const out = try a.alloc(Point, @intFromFloat(size));
    const d = try derivatives(a, knots, flat);
    const step = length / @as(f32, @floatFromInt(out.len - 1));
    var x: f32 = 0;
    var edge: usize = 1;
    var info: usize = 1;
    for (out, 0..) |*p, i| {
        while (edge + 1 < knots.len and x > knots[edge]) edge += 1;
        const j = edge - 1;
        const span = knots[edge] - knots[j];
        const t = (x - knots[j]) / span;
        const change = flat[edge].sub(flat[j]);
        const left = d[j].scaled(span).sub(change);
        const right = change.sub(d[edge].scaled(span));
        const base = flat[j].scaled(1 - t).add(flat[edge].scaled(t));
        const bend = left.scaled(1 - t).add(right.scaled(t));
        const v = base.add(bend.scaled(t * (1 - t)));
        x += step;
        // Metadata uses multiplication, unlike the spline's repeated addition.
        const mark = @as(f32, @floatFromInt(i)) * step;
        while (info + 1 < knots.len and mark > knots[info]) info += 1;
        const u = (mark - knots[info - 1]) / (knots[info] - knots[info - 1]);
        const l = points[info - 1];
        const r = points[info];
        p.* = .{ .xyz = .{ v.x, lerp(l.xyz[1], r.xyz[1], u), v.y }, .effect = l.effect.between(r.effect, u) };
    }
    return out;
}

pub fn bezier(a: Allocator, points: []const Point) ![]const Point {
    if (points.len < 4 or (points.len - 1) % 3 != 0) return error.InvalidBezier;
    const out = try a.alloc(Point, (points.len - 1) / 3 * 60);
    for (out, 0..) |*p, i| {
        const j = i % 60;
        const span = points[i / 60 * 3 ..][0..4];
        const t = @as(f32, @floatFromInt(j)) / 59;
        const u = 1 - t;
        const u_squared = u * u;
        const t2 = t * t;
        for (0..3) |k| {
            p.xyz[k] = span[0].xyz[k] * (u_squared * u) + span[1].xyz[k] * u_squared * t * 3 + span[2].xyz[k] * u * t2 * 3 + span[3].xyz[k] * (t2 * t);
        }
        p.effect = switch (j) {
            0 => span[0].effect,
            59 => span[3].effect,
            else => span[0].effect.between(span[3].effect, t),
        };
    }
    return out;
}
