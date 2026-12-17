//! Platform and gear motion from authored curves. Keep mutable polygons
//! and clocks local to the match. Static regions retain the catalog rings.
const std = @import("std");
const map = @import("maps.zig");
const track = @import("../core/track.zig");
const Match = @import("../sim/match.zig").Match;
const Vec = track.Vec;
const Allocator = std.mem.Allocator;
const step: f32 = 1.0 / 60.0;

pub const Key = struct { time: f32, value: f32, inSlope: f32, outSlope: f32 };

pub const Spec = struct {
    regions: []const u32,
    // RotateAreaAction
    pivot: [2]f32 = .{ 0, 0 },
    rotation: f32 = 0,
    duration: f32 = 0,
    // MovingPlatformAction
    order: []const u32 = &.{},
    times: []const f32 = &.{},
    initial: u32 = 0,
    x: []const Key = &.{},
    z: []const Key = &.{},
    yaw: []const Key = &.{},

    pub fn validate(q: Spec, count: usize) !void {
        if (q.regions.len == 0 or q.regions.len > count) return error.InvalidPlatform;
        for (q.regions) |id| if (id >= count) return error.InvalidPlatform;
        if (q.duration != 0) {
            if (q.duration < step or q.duration > 60 or @abs(q.rotation) > 3600) return error.InvalidPlatform;
            return;
        }
        if (q.initial >= q.times.len or q.order.len == 0) return error.InvalidPlatform;
        for (q.times) |v| if (v < 0 or v > 300) return error.InvalidPlatform;
        for (q.order) |id| if (id >= q.times.len) return error.InvalidPlatform;
        for ([_][]const Key{ q.x, q.z, q.yaw }) |curve| {
            if (curve.len > 4096) return error.InvalidPlatform;
            if (curve.len == 0) continue;
            for (curve[1..], curve[0 .. curve.len - 1]) |b, a| if (a.time >= b.time) return error.InvalidPlatform;
        }
    }

    fn pose(q: Spec, t: f32) Pose {
        return .{ .pivot = .{ .x = evaluate(q.x, t), .y = -evaluate(q.z, t) }, .angle = evaluate(q.yaw, t) };
    }
};

// The stock platform clips contain unweighted cubic Hermite keys.
fn evaluate(keys: []const Key, t: f32) f32 {
    if (keys.len == 0) return 0;
    if (t <= keys[0].time) return keys[0].value;
    for (keys[1..], keys[0 .. keys.len - 1]) |b, a| {
        if (t > b.time) continue;
        if (t == b.time) return b.value;
        const span = b.time - a.time;
        const u = (t - a.time) / span;
        const v = 1 - u;
        return (1 + 2 * u) * v * v * a.value + u * v * v * span * a.outSlope + (1 + 2 * v) * u * u * b.value - v * u * u * span * b.inSlope;
    }
    return keys[keys.len - 1].value;
}

const Pose = struct { pivot: Vec, angle: f32 };

const Transform = struct {
    pivot: Vec,
    delta: Vec,
    sin: f32,
    cos: f32,

    fn init(pivot: Vec, angle: f32, delta: Vec) Transform {
        return .{ .pivot = pivot, .delta = delta, .sin = @sin(-angle), .cos = @cos(-angle) };
    }
    // Vector2.RotateAroundPoint (12857c0) negates the supplied angle.
    fn point(t: Transform, p: Vec) Vec {
        const v = p.sub(t.pivot);
        return (Vec{ .x = v.x * t.cos - v.y * t.sin, .y = v.y * t.cos + v.x * t.sin }).add(t.pivot).add(t.delta);
    }
};

const Ring = struct {
    edges: [][4]f32,

    fn copy(a: Allocator, r: track.Ring) !Ring {
        return .{ .edges = try a.dupe([4]f32, r.edges) };
    }
    fn transform(r: Ring, t: Transform) track.Ring {
        const inf = std.math.inf(f32);
        var bounds = [4]f32{ inf, inf, -inf, -inf };
        for (r.edges) |*e| {
            const p = t.point(.{ .x = e[0], .y = e[1] });
            const q = t.point(.{ .x = e[2], .y = e[3] });
            e.* = .{ p.x, p.y, q.x, q.y };
            bounds = .{ @min(bounds[0], p.x), @min(bounds[1], p.y), @max(bounds[2], p.x), @max(bounds[3], p.y) };
        }
        return .{ .edges = r.edges, .bounds = bounds };
    }
};
const Polygon = struct {
    current: track.Area,
    outer: Ring,
    holes: []Ring,
    views: []track.Ring,

    fn copy(a: Allocator, src: track.Area) !Polygon {
        const outer = try Ring.copy(a, src.outer);
        const holes = try a.alloc(Ring, src.holes.len);
        const views = try a.dupe(track.Ring, src.holes);
        for (src.holes, holes, views) |r, *hole, *v| {
            hole.* = try Ring.copy(a, r);
            v.edges = hole.edges;
        }
        var current = src;
        current.outer.edges = outer.edges;
        current.holes = views;
        return .{ .current = current, .outer = outer, .holes = holes, .views = views };
    }
    fn transform(p: *Polygon, t: Transform) void {
        p.current.outer = p.outer.transform(t);
        for (p.holes, p.views) |hole, *view| view.* = hole.transform(t);
    }
};

const Animation = struct {
    current: f64 = 0,
    destination: f64 = 0,
    cursor: u32 = 0,
    // Consecutive short waves can queue several concurrent spins.
    // All share a duration. Store counts by expiration tick modulo it.
    spins: u32 = 0,
    ending: []u32 = &.{},
};
pub const State = struct {
    polygons: []?Polygon = &.{},
    animations: []Animation = &.{},
    moving: bool = false,

    pub fn init(a: Allocator, spec: *const map.Spec, source: ?*const State) !State {
        if (spec.motions.len == 0) return .{};
        var s = State{ .polygons = try a.alloc(?Polygon, spec.regions.len), .animations = try a.alloc(Animation, spec.motions.len) };
        @memset(s.polygons, null);
        @memset(s.animations, .{});
        if (source) |old| {
            @memcpy(s.animations, old.animations);
            s.moving = old.moving;
        }
        for (spec.motions, s.animations, 0..) |q, *anim, i| {
            if (q.duration == 0) continue;
            const frames: u32 = @intFromFloat(q.duration * 60);
            anim.ending = try a.alloc(u32, frames);
            if (source) |old| @memcpy(anim.ending, old.animations[i].ending) else @memset(anim.ending, 0);
        }
        for (spec.motions) |q| for (q.regions) |i| {
            if (s.polygons[i] != null) continue;
            const geometry = if (source) |old| old.polygons[i].?.current else spec.regions[i].area;
            s.polygons[i] = try Polygon.copy(a, geometry);
        };
        return s;
    }

    pub fn region(s: *const State, index: u32, fallback: track.Area) track.Area {
        if (s.polygons.len != 0) if (s.polygons[index]) |p| return p.current;
        return fallback;
    }

    fn move(s: *State, m: *Match, q: Spec, t: Transform) void {
        for (m.towers.items) |*tower| {
            const owned = map.regionAt(m, tower) orelse continue;
            if (std.mem.findScalar(u32, q.regions, owned) == null) continue;
            tower.pos = t.point(tower.pos);
        }
        for (q.regions) |i| {
            const p = &s.polygons[i].?;
            p.transform(t);
            m.maps.areas[i] = p.current;
        }
        m.dirty = true;
    }

    // MovingPlatformAction.MoveSimAreas (12c7840) rotates about the old
    // clip position before translating the region and its occupants.
    fn seek(s: *State, m: *Match, q: Spec, anim: *Animation, to: f64) void {
        if (anim.current == to) return;
        const before = q.pose(@floatCast(anim.current));
        const after = q.pose(@floatCast(to));
        const angle = -(after.angle - before.angle) * track.radians;
        s.move(m, q, Transform.init(before.pivot, angle, after.pivot.sub(before.pivot)));
        anim.current = to;
    }

    pub fn ready(s: *State, m: *Match) void {
        for (m.data().maps.motions, s.animations) |q, *anim| if (q.duration == 0) {
            const elapsed = m.number - 1;
            anim.cursor = elapsed;
            const state = if (elapsed == 0) q.initial else q.order[(elapsed - 1) % q.order.len];
            anim.destination = q.times[state];
            s.seek(m, q, anim, anim.destination);
        };
    }

    pub fn start(s: *State, m: *Match, index: u32) void {
        const q = m.data().maps.motions[index];
        const anim = &s.animations[index];
        if (q.duration != 0) {
            // PerformAction (12ccb90) starts at elapsed + 1.
            anim.spins += 1;
            anim.ending[m.tick % anim.ending.len] += 1;
            s.moving = true;
            return;
        }
        anim.destination = q.times[q.order[anim.cursor % q.order.len]];
        anim.cursor += 1;
        s.moving = true;
    }

    pub fn advance(s: *State, m: *Match) void {
        s.moving = false;
        for (m.data().maps.motions, s.animations) |q, *anim| {
            if (q.duration != 0) {
                if (anim.spins == 0) continue;
                // Unity get_Def (182bbc0) negates the authored angle.
                // Process (12cccb0) accumulates one step per pending spin.
                const delta = (-q.rotation * track.radians / q.duration) * step;
                const angle = delta * @as(f32, @floatFromInt(anim.spins));
                s.move(m, q, Transform.init(.{ .x = q.pivot[0], .y = q.pivot[1] }, angle, .{}));
                const slot = (m.tick + 1) % anim.ending.len;
                anim.spins -= anim.ending[slot];
                anim.ending[slot] = 0;
                if (anim.spins != 0) s.moving = true;
                continue;
            }
            if (anim.current == anim.destination) continue;
            const dest = anim.destination;
            const to = if (anim.current < dest) @min(dest, anim.current + step) else @max(dest, anim.current - step);
            s.seek(m, q, anim, to);
            if (to != dest) s.moving = true;
        }
        if (m.towers.items.len != 0) m.refresh();
    }
};
