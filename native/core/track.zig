//! Coordinates and path cache semantics for Steam build 27219645.
const std = @import("std");

pub const radians: f32 = std.math.pi / 180.0;
pub const degrees: f32 = 180.0 / std.math.pi;
pub const camera: f32 = @floatCast(@tan(@as(f64, @as(f32, 60.0 * radians))));
pub const interval: f32 = 0.01;

// Vector2.AngleBetween (12850f0) and Rotate (1285890) use single
// precision CRT calls in the Windows build. Rounding a double instead
// can change a homing shot by one float, then change a later collision.
const trig = @import("trig.zig");
const bearing = trig.atan2f;

pub const Vec = extern struct {
    x: f32 = 0,
    y: f32 = 0,

    pub fn add(a: Vec, b: Vec) Vec {
        return .{ .x = a.x + b.x, .y = a.y + b.y };
    }
    pub fn sub(a: Vec, b: Vec) Vec {
        return .{ .x = a.x - b.x, .y = a.y - b.y };
    }
    pub fn scaled(a: Vec, factor: f32) Vec {
        return .{ .x = a.x * factor, .y = a.y * factor };
    }
    pub fn cross(a: Vec, b: Vec) f32 {
        return a.x * b.y - a.y * b.x;
    }
    pub fn len2(a: Vec) f32 {
        return a.x * a.x + a.y * a.y;
    }
    pub fn rotation(a: Vec) f32 {
        return bearing(a.x, a.y) * degrees;
    }
    pub fn forward(angle: f32) Vec {
        const dir = trig.sincos(angle * radians);
        return .{ .x = dir.sin, .y = dir.cos };
    }
    pub fn rotated(a: Vec, angle: f32) Vec {
        const dir = forward(angle);
        return .{ .x = dir.y * a.x + dir.x * a.y, .y = dir.y * a.y - dir.x * a.x };
    }
    pub fn randomOffset(rng: *@import("random.zig").Stream, radius: f32) Vec {
        // Vector3.RandomOffsetFromRadius (1287b90) rounds the sampled
        // radius before multiplying by either direction component.
        const distance = rng.single() * radius;
        return (Vec{ .x = distance }).rotated(rng.single() * 360);
    }
    pub fn angleTo(a: Vec, b: Vec) f32 {
        const r1 = bearing(a.y, a.x);
        const r2 = bearing(b.y, b.x);
        var angle = r1 - r2;
        if (angle > std.math.pi) angle -= 2 * std.math.pi;
        if (angle < -std.math.pi) angle += 2 * std.math.pi;
        return angle * degrees;
    }
};

// Bytes are borrowed for the life of a match. A branch need never copy a map.
pub const Cache = extern struct {
    points: [*]align(1) const Vec,
    heights: ?[*]align(1) const f32,
    count: u32,
    height_count: u32,

    fn index(distance: f32) usize {
        return @intFromFloat(@max(0, distance / interval));
    }
    pub fn sample(self: Cache, distance: f32) Vec {
        return self.points[@min(self.count - 1, index(distance))];
    }
    pub fn height(self: Cache, distance: f32) f32 {
        if (self.heights) |h| return h[@min(self.height_count - 1, index(distance))];
        return 0;
    }
};

pub const Effect = struct {
    no_target: bool = false,
    scale: f32 = 1,
    moab_scale: f32 = 1,
    immune: bool,
    moab_immune: bool,
    speed: f32,
};

pub const Branch = struct {
    id: u32,
    group: enum { all, bloon, moab } = .all,

    fn matches(b: Branch, moab: bool) bool {
        return b.group == .all or moab == (b.group == .moab);
    }
};

// Splitter.Rout (12a2470) advances when an entity reaches the junction.
// Separate ordinary/blimp counters mirror MoabOnlySplitter.Rout (12a6c60).
pub const Cursor = struct {
    inbound: [3]u32 = @splat(0),
    outbound: [3]u32 = @splat(0),

    // PathManager.Reset (12abea0) calls Splitter.Reset (12a2390) on
    // both routers. Only nextPathIndex is cleared. Typed indices survive.
    pub fn reset(c: *Cursor) void {
        c.inbound[0] = 0;
        c.outbound[0] = 0;
    }

    fn choose(counts: *[3]u32, choices: []const Branch, paths: []const Path, moab: ?bool) ?u32 {
        var compatible: u32 = 0;
        var available: u32 = 0;
        for (choices) |branch| {
            if (!paths[branch.id].enabled) continue;
            available += 1;
            if (moab != null and branch.matches(moab.?)) compatible += 1;
        }
        if (available == 0) return null;
        const filtered = compatible != 0 and choices[0].group != .all;
        const count = if (filtered) compatible else available;
        const cursor = &counts[if (filtered) @as(usize, if (moab.?) 2 else 1) else 0];
        if (cursor.* >= count) cursor.* = 0;
        var at = cursor.*;
        cursor.* += 1;
        for (choices) |branch| {
            if (!paths[branch.id].enabled or (filtered and !branch.matches(moab.?))) continue;
            if (at == 0) return branch.id;
            at -= 1;
        }
        unreachable;
    }

    // Path.DistanceToPath (12ad580) preserves overshoot at a boundary,
    // including backwards travel from a knockback or a reversed projectile.
    pub fn route(cursors: []Cursor, paths: []const Path, index: *u32, d: *f32, moab: ?bool) bool {
        var transitions: usize = 0;
        while (transitions < paths.len) : (transitions += 1) {
            const path = &paths[index.*];
            if (d.* >= path.length) {
                if (path.next.len == 0 or index.* >= cursors.len) return false;
                const next = choose(&cursors[index.*].outbound, path.next, paths, moab) orelse return false;
                d.* -= path.length;
                index.* = next;
            } else if (d.* < 0) {
                if (path.previous.len == 0) {
                    d.* = 0;
                    return true;
                }
                if (index.* >= cursors.len) return false;
                const prev = choose(&cursors[index.*].inbound, path.previous, paths, moab) orelse return false;
                index.* = prev;
                d.* += paths[prev].length;
            } else return true;
        }
        return false;
    }
};

// Path.get_MaxDistUntilLeak (12b0160) and get_MaxDistUntilSpawnFromPathEnd
// (12b01e0) select the longest reachable branch. Resolve both directions
// once, rejecting cyclic splitter chains before any match can reference them.
const Walk = enum { fresh, visiting, measured };
fn measure(paths: []const Path, index: usize, state: []Walk, lengths: []f32, comptime forward: bool) error{InvalidRoute}!f32 {
    if (index >= paths.len or state[index] == .visiting) return error.InvalidRoute;
    if (state[index] == .measured) return lengths[index];
    state[index] = .visiting;
    const path = &paths[index];
    const choices = if (forward) path.next else path.previous;
    if (choices.len > 1024 or (choices.len != 0 and (if (forward) path.length != path.leak else path.spawn != 0))) return error.InvalidRoute;
    var maximum: f32 = 0;
    for (choices) |branch| maximum = @max(maximum, try measure(paths, branch.id, state, lengths, forward));
    lengths[index] = maximum + (if (forward) path.leak else path.length - path.spawn);
    state[index] = .measured;
    return lengths[index];
}

fn resolve(a: std.mem.Allocator, paths: []const Path, output: ?[]Path) !void {
    if (paths.len > 1024) return error.InvalidRoute;
    const state = try a.alloc(Walk, paths.len);
    defer a.free(state);
    const lengths = try a.alloc(f32, paths.len);
    defer a.free(lengths);
    inline for (.{ true, false }) |forward| {
        @memset(state, .fresh);
        for (paths, 0..) |_, index| _ = try measure(paths, index, state, lengths, forward);
        for (paths, 0..) |*path, index| {
            var maximum: f32 = 0;
            for (if (forward) path.next else path.previous) |branch| maximum = @max(maximum, lengths[branch.id]);
            const field = if (forward) "after" else "before";
            if (output) |dest| @field(dest[index], field) = maximum else if (@field(path, field) != maximum) return error.InvalidRoute;
        }
    }
}

pub fn calculateLengths(a: std.mem.Allocator, paths: []Path) !void {
    try resolve(a, paths, paths);
}

pub fn validateLengths(a: std.mem.Allocator, paths: []const Path, connected: bool) !void {
    var linked = false;
    for (paths) |*path| if (path.previous.len != 0 or path.next.len != 0) {
        linked = true;
        break;
    };
    if (linked != connected) return error.InvalidRoute;
    if (linked) try resolve(a, paths, null);
}

pub fn markActive(paths: []Path, index: u32) void {
    const path = &paths[index];
    if (path.active or !path.enabled) return;
    path.active = true;
    for (path.next) |branch| markActive(paths, branch.id);
}

pub const Path = struct {
    enabled: bool = true,
    hidden: bool = false,
    previous: []const Branch = &.{},
    next: []const Branch = &.{},
    before: f32 = 0,
    after: f32 = 0,

    active: bool = true,
    length: f32,
    spawn: f32,
    boss_spawn: f32 = 40,
    leak: f32,
    bends: []const f32 = &.{},
    angles: []const f32 = &.{},
    effects: []const Effect = &.{},
    targetable: []const bool = &.{},
    // Unsampled, user-authored paths use explicit line segments.
    segments: []const [5]f64 = &.{},
    scale: f64 = 1,

    // PathManager.GetPathSegmentsInRange (12ab0a0) hides a disabled
    // path only when its author marked it hidden. Some switchable lanes
    // remain valid ground targets before any bloon is routed to them.
    pub fn visible(path: *const Path) bool {
        return path.enabled or !path.hidden;
    }

    pub fn remaining(path: *const Path, d: f32) f32 {
        return path.leak + path.after - d;
    }

    pub fn progress(path: *const Path, d: f32) f32 {
        const offset = (path.before + (path.length - path.spawn)) - path.length;
        return (d + offset) / (path.leak + path.after + offset);
    }

    pub fn point(self: Path, cache: Cache, distance: f32) Vec {
        if (cache.count != 0) {
            const p = cache.sample(distance);
            return .{ .x = p.x, .y = p.y - 4 };
        }
        return self.pathPoint(cache, distance);
    }

    /// DistanceToPointInfo returns the path position before the bloon offset.
    pub fn pathPoint(self: Path, cache: Cache, distance: f32) Vec {
        if (cache.count != 0) return cache.sample(distance);
        const offset = @as(f64, distance) * self.scale;
        var from: f64 = 0;
        for (self.segments, 0..) |segment, i| {
            if (offset < segment[4] or i == self.segments.len - 1) {
                return .{
                    .x = @floatCast(segment[0] + segment[2] * (offset - from)),
                    .y = @floatCast(segment[1] + segment[3] * (offset - from)),
                };
            }
            from = segment[4];
        }
        unreachable;
    }

    pub fn midpoint(self: *const Path, distance: f32) f32 {
        // Path.Init (12ae890), PathSegment.ctor (12ac690).
        const start = @trunc(distance / 7) * 7;
        return start + (@min(start + 7, self.length) - start) * 0.5;
    }

    pub fn center(self: *const Path, cache: Cache, distance: f32) Vec {
        return cache.sample(self.midpoint(distance));
    }

    // PathSegment.GatherPathInfoData (12ac460) samples the segment centre.
    // Path.IsSegmentInRange (12af0a0) filters it independently of the
    // live bloon's invulnerability, even for a global query.
    pub fn canTargetSegment(self: *const Path, distance: f32, moab: ?bool) bool {
        if (self.targetable.len != 0) {
            const index: usize = @intFromFloat(distance / 7);
            if (index >= self.targetable.len or !self.targetable[index]) return false;
        }
        if (self.effects.len == 0) return true;
        const flags = self.effect(self.midpoint(distance));
        if (self.targetable.len == 0 and flags.no_target) return false;
        if (moab) |only| return if (only) !flags.moab_immune else !flags.immune;
        return !flags.immune or !flags.moab_immune;
    }

    pub fn bend(self: Path, distance: f32) usize {
        const sample = @trunc(distance / interval) * interval;
        var lo: usize = 0;
        var hi = self.bends.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (self.bends[mid] <= sample) lo = mid + 1 else hi = mid;
        }
        return lo -| 1;
    }

    pub fn exitDistance(self: Path, cache: Cache) f32 {
        var count = cache.count;
        while (count > 0) {
            count -= 1;
            const p = cache.points[count];
            if (@abs(p.x) > 150 or @abs(p.y) > 116) continue;
            const distance = @as(f32, @floatFromInt(count)) * interval;
            if (self.effects.len == 0 or !self.effect(distance).immune) return distance;
        }
        return self.leak;
    }

    pub fn heading(self: Path, distance: f32) f32 {
        if (self.angles.len == 0) return 0;
        const a = self.angles[@min(self.bend(distance), self.angles.len - 1)];
        return if (a < 0) a + 360 else a;
    }

    pub fn effect(self: Path, distance: f32) Effect {
        const i = self.bend(distance);
        const a = self.effects[i];
        if (i + 1 == self.effects.len) return a;
        const b = self.effects[i + 1];
        const t = (distance - self.bends[i]) / (self.bends[i + 1] - self.bends[i]);
        return .{
            .speed = a.speed * (1 - t) + b.speed * t,
            .scale = a.scale * (1 - t) + b.scale * t,
            .moab_scale = a.moab_scale * (1 - t) + b.moab_scale * t,
            .no_target = a.no_target and b.no_target,
            .immune = a.immune and b.immune,
            .moab_immune = a.moab_immune and b.moab_immune,
        };
    }
};

pub const Wall = struct {
    height: f32,
    edges: []const [4]f32,

    fn blocks(wall: Wall, p: Vec, delta: Vec) bool {
        for (wall.edges) |edge| {
            const a = Vec{ .x = edge[0], .y = edge[1] };
            const side = Vec{ .x = edge[2] - a.x, .y = edge[3] - a.y };
            const d = delta.cross(side);
            if (d == 0) continue;
            // Math.FindIntersectionLineLine (125e270) rounds the
            // reciprocal once before the two inclusive endpoint tests.
            const inverse = 1.0 / d;
            const diff = a.sub(p);
            const t = inverse * diff.cross(side);
            if (t < 0 or t > 1) continue;
            const u = inverse * diff.cross(delta);
            if (u >= 0 and u <= 1) return true;
        }
        return false;
    }
};

pub const Ring = struct {
    edges: []const [4]f32,
    bounds: [4]f32,

    pub fn inside(ring: Ring, p: Vec) bool {
        const box = ring.bounds;
        if (p.x < box[0] or p.x > box[2] or p.y < box[1] or p.y > box[3]) return false;
        var winding: i32 = 0;
        for (ring.edges) |edge| {
            const up = edge[1] <= p.y;
            if (up == (edge[3] <= p.y)) continue;
            const d = (edge[2] - edge[0]) * (p.y - edge[1]) - (edge[3] - edge[1]) * (p.x - edge[0]);
            if (up and d > 0) winding += 1;
            if (!up and d < 0) winding -= 1;
        }
        return winding != 0;
    }
};

pub const Area = struct {
    track: bool = false,
    ground: bool = false,
    outer: Ring,
    holes: []const Ring,
    height: f32,

    pub fn inside(area: Area, p: Vec) bool {
        if (!area.outer.inside(p)) return false;
        for (area.holes) |hole| if (hole.inside(p)) return false;
        return true;
    }
};

pub const Terrain = struct {
    walls: []const Wall = &.{},
    circles: []const [4]f32 = &.{},
    areas: []const Area = &.{},

    pub fn elevation(self: Terrain, pos: Vec) f32 {
        for (self.areas) |area| if (area.inside(pos)) return area.height;
        return 0;
    }

    pub const Intersection = struct { time: f32, edge: Vec };

    pub fn intersect(self: Terrain, from: Vec, to: Vec, height: f32) ?Intersection {
        const delta = to.sub(from);
        var first: ?Intersection = null;
        for (self.walls) |wall| {
            if (height > wall.height) continue;
            for (wall.edges) |edge| {
                const side = Vec{ .x = edge[2] - edge[0], .y = edge[3] - edge[1] };
                const denom = delta.cross(side);
                if (denom == 0) continue;
                const diff = Vec{ .x = edge[0] - from.x, .y = edge[1] - from.y };
                const t = diff.cross(side) / denom;
                if (t <= 0 or t > 1 or first != null and t >= first.?.time) continue;
                const u = diff.cross(delta) / denom;
                if (u >= 0 and u <= 1) first = .{ .time = t, .edge = side };
            }
        }
        return first;
    }

    pub fn clear(self: Terrain, p: Vec, height: f32, target: Vec) bool {
        for (self.walls) |wall| {
            if (height < wall.height and wall.blocks(p, target.sub(p))) return false;
        }
        return true;
    }

    pub fn stops(self: Terrain, pos: Vec, height: f32, radius: f32) bool {
        for (self.circles) |circle| {
            if (height >= circle[2]) continue;
            const reach = radius + circle[3];
            if (pos.sub(.{ .x = circle[0], .y = circle[1] }).len2() <= reach * reach) return true;
        }
        return false;
    }
};
