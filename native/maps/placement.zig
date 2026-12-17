//! Map.CanPlace, surface precedence, and full-size tower collisions.
const std = @import("std");
const track = @import("../core/track.zig");
const Vec = track.Vec;
const Box = [4]f32;

pub const Shape = struct {
    radius: f32,
    width: f32 = 0,
    height: f32 = 0,

    nonblocking: bool = false,

    pub fn scaled(s: Shape, factor: f32) Shape {
        return .{ .radius = s.radius * factor, .width = s.width * factor, .height = s.height * factor, .nonblocking = s.nonblocking };
    }

    fn bounds(s: Shape, p: Vec, scale: f32) Box {
        const w = s.width * scale;
        const h = s.height * scale;
        return .{ p.x - w, p.y - h, p.x + w, p.y + h };
    }

    pub fn overlaps(a: Shape, p: Vec, b: Shape, q: Vec) bool {
        if (a.width == 0 and b.width == 0) {
            const r = a.radius + b.radius;
            return p.sub(q).len2() < r * r;
        }
        if (a.width == 0) return b.overlaps(q, a, p);
        const x = a.bounds(p, 0.5);
        if (b.width != 0) {
            const y = b.bounds(q, 0.5);
            return x[0] < y[2] and y[0] < x[2] and x[1] < y[3] and y[1] < x[3];
        }
        const closest = Vec{ .x = std.math.clamp(q.x, x[0], x[2]), .y = std.math.clamp(q.y, x[1], x[3]) };
        return closest.sub(q).len2() < b.radius * b.radius;
    }
};

pub const Surface = struct {
    // One bit per shop entry, precomputed from its size, area and class filters.
    types: u64,
    allowed: u64,
    water: bool = false,
    shallow: bool = false,
    land: bool = false,
};

pub const Site = struct { pos: Vec, valid: bool };
pub const Location = struct {
    height: f32 = 0,
    water: bool = false,
    dependent: bool = false,
    platform: ?i64 = null,
    host: ?i64 = null,
    scale: f32 = 1,
    range_bonus: f32 = 0,
    coating: Coating = .{},
};

// Map.ZoneAllowsPlacement (12a1380). Only the opposite base terrain is
// convertible. Tracks, blockers and explicit class restrictions still apply.
pub const Zones = struct { ice: ?f32 = null, water: ?f32 = null };
pub const Coating = struct {
    ammo: u32 = 0,
    cap: u32 = 0,
    refresh: u32 = 0,
};
pub const Platform = struct {
    local: track.Ring,
    height: f32,
    targets: u64,
    separate: bool,
    sell: bool,
    shallow: bool = false,
    scale: f32 = 1,
    land_range: f32 = 0,
    water_range: f32 = 0,
    coating: Coating = .{},
    water: bool = false,

    pub fn accepts(q: Platform, shop: u32, shape: Shape, p: Vec) bool {
        return q.targets & (@as(u64, 1) << @intCast(shop)) != 0 and !touches(q.local, shape, p);
    }
};

fn lineBox(edge: Box, box: Box) bool {
    var low: f32 = 0;
    var high: f32 = 1;
    inline for (0..2) |axis| {
        const d = edge[axis + 2] - edge[axis];
        if (d == 0) {
            if (edge[axis] < box[axis] or edge[axis] > box[axis + 2]) return false;
        } else {
            const l = (box[axis] - edge[axis]) / d;
            const h = (box[axis + 2] - edge[axis]) / d;
            low = @max(low, @min(l, h));
            high = @min(high, @max(l, h));
            if (low > high) return false;
        }
    }
    return true;
}

fn lineCircle(e: Box, p: Vec, r: f32) bool {
    const delta = Vec{ .x = e[2] - e[0], .y = e[3] - e[1] };
    const diff = Vec{ .x = e[0] - p.x, .y = e[1] - p.y };
    const a = delta.len2();
    if (a == 0) return false;
    const b = 2 * (diff.x * delta.x + diff.y * delta.y);
    const c = diff.len2() - r * r;
    const disc = b * b - 4 * a * c;
    if (disc < 0) return false;
    const root = @sqrt(disc);
    const lo = (-b - root) / (2 * a);
    const hi = (-b + root) / (2 * a);
    return (lo >= 0 and lo <= 1) or (hi >= 0 and hi <= 1);
}

fn touches(ring: track.Ring, shape: Shape, p: Vec) bool {
    const radius = shape.radius * 0.75;
    const bounds = shape.bounds(p, 0.375);
    const dx = @max(radius, bounds[2] - p.x);
    const dy = @max(radius, bounds[3] - p.y);
    const box = ring.bounds;
    if (p.x - dx > box[2] or p.y - dy > box[3] or p.x + dx < box[0] or p.y + dy < box[1]) return false;
    for (ring.edges) |e| {
        if (@max(e[0], e[2]) < p.x - dx or @min(e[0], e[2]) > p.x + dx or
            @max(e[1], e[3]) < p.y - dy or @min(e[1], e[3]) > p.y + dy) continue;
        if (shape.width != 0 and lineBox(e, bounds) or lineCircle(e, p, radius)) return true;
    }
    return false;
}

fn intersects(area: track.Area, shape: Shape, p: Vec) bool {
    if (touches(area.outer, shape, p)) return true;
    for (area.holes) |h| if (touches(h, shape, p)) return true;
    return false;
}

fn permits(s: Surface, mask: u64, zones: Zones) bool {
    return s.types & mask != 0 or zones.ice != null and s.water or zones.water != null and s.land;
}

pub fn location(areas: []const track.Area, rules: []const Surface, shop: u32, shape: Shape, sites: []const Site, p: Vec, zones: Zones) ?Location {
    if (!std.math.isFinite(p.x) or !std.math.isFinite(p.y)) return null;
    if (areas.len == 0) {
        for (sites) |s| if (s.pos.x == p.x and s.pos.y == p.y and s.valid) return .{};
        return null;
    }
    if (@abs(p.x) > 150 - shape.radius or @abs(p.y) > 116 - shape.radius) return null;
    const mask = @as(u64, 1) << @intCast(shop);
    for (areas, rules, 0..) |area, rule, i| {
        if (!area.inside(p)) continue;
        if (area.height >= 250 or !permits(rule, mask, zones) or rule.allowed & mask == 0) return null;
        const converted = rule.types & mask == 0;
        const submerged = rule.land and zones.water != null;
        const dz: f32 = if (converted and rule.water) zones.ice orelse 0 else if (submerged) zones.water.? else 0;
        const result = Location{ .height = area.height + dz, .water = rule.water or rule.shallow or submerged, .dependent = converted or submerged };
        for (areas, rules, 0..) |other, s, j| {
            if (i == j or other.height < area.height or other.height - area.height > 5) continue;
            if (!permits(s, mask, zones) and intersects(other, shape, p)) return null;
        }
        if (!intersects(area, shape, p)) return result;
        for (areas, rules, 0..) |other, s, j| {
            if (i == j or @abs(other.height - area.height) > 5 or !other.inside(p)) continue;
            if (!permits(s, mask, zones)) return null;
            if (!intersects(other, shape, p)) return result;
        }
        return null;
    }
    return null;
}

// The asset importer asks the same geometry code as the runtime for the
// initial shop grid. Input and output are row-major by shop, then point.
pub const Grid = struct {
    areas: []const track.Area,
    surfaces: []const Surface,
    shapes: []const Shape,
    points: []const Vec,
    forced_slot: ?usize = null,
    occupied: []const struct { pos: Vec, shape: Shape } = &.{},
};

pub fn grid(input: Grid, out: []u8) !void {
    if (input.shapes.len > 64 or input.areas.len != input.surfaces.len or
        input.shapes.len * input.points.len != out.len) return error.InvalidPlacementGrid;
    var index: usize = 0;
    for (input.shapes, 0..) |shape, i| {
        // A forced-release, zero-radius sub-tower has no legal grid sites.
        if (input.forced_slot == i) {
            @memset(out[index..][0..input.points.len], 0);
            index += input.points.len;
            continue;
        }
        if (shape.radius <= 0 or shape.width < 0 or shape.height < 0) return error.InvalidFootprint;
        for (input.points) |point| {
            var valid = location(input.areas, input.surfaces, @intCast(i), shape, &.{}, point, .{}) != null;
            if (valid) for (input.occupied) |site| {
                if (shape.overlaps(point, site.shape, site.pos)) {
                    valid = false;
                    break;
                }
            };
            out[index] = @intFromBool(valid);
            index += 1;
        }
    }
}
