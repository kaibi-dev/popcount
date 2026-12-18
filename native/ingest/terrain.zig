//! Geometry interpretation shared by base placement, elevated platforms and
//! temporary deployments. A blocker retains its original order, while areas
//! use reverse insertion order to break ties in height.
const std = @import("std");
const track = @import("../core/track.zig");
const place = @import("../maps/placement.zig");
const json = @import("json.zig");
const Allocator = std.mem.Allocator;
const Text = json.Text;
const Node = json.Node;

pub const SiteRule = struct {
    name: Text,
    radius: f32,
    category: u32,
    types: []const Text,
    fn size(s: SiteRule) Text {
        return if (s.radius <= 6) "small" else if (s.radius == 7) "medium" else if (s.radius == 8) "large" else "XL";
    }
    pub fn has(s: SiteRule, t: Text) bool {
        for (s.types) |kind| if (json.eq(kind, t)) return true;
        return false;
    }
};

// FilterTowerByPlaceableArea.FilterTower (e19320) treats exclusively
// aquatic models separately from amphibious towers on water.
pub fn aquatic(rules: []const SiteRule, exclusive: bool) u64 {
    var mask: u64 = 0;
    for (rules, 0..) |rule, i| {
        if (exclusive and rule.has("land")) continue;
        if (rule.has("water") or rule.has("waterMermonkey")) mask |= @as(u64, 1) << @intCast(i);
    }
    return mask;
}

pub fn ring(a: Allocator, vertices: Node) !track.Ring {
    const pts = try json.points(a, vertices);
    if (pts.len < 2) return error.EmptyPolygon;
    var box = [4]f32{ pts[0].x, pts[0].y, pts[0].x, pts[0].y };
    var edges: std.ArrayList([4]f32) = .empty;
    try edges.ensureTotalCapacity(a, pts.len);
    for (pts, 0..) |p, i| {
        const next = pts[(i + 1) % pts.len];
        if (p.x == next.x and p.y == next.y) continue;
        box = .{ @min(box[0], p.x), @min(box[1], p.y), @max(box[2], p.x), @max(box[3], p.y) };
        edges.appendAssumeCapacity(.{ p.x, p.y, next.x, next.y });
    }
    if (edges.items.len == 0) return error.EmptyPolygon;
    return .{ .edges = edges.items, .bounds = box };
}

pub fn allowed(r: Node, rules: []const SiteRule) !u64 {
    if (rules.len > 64) return error.ShopLimit;
    const sizes = r.get("sizes");
    const blocked = try r.items("exclude");
    var sets: u32 = 0;
    const categories = [_]Text{ "Primary", "Military", "Magic", "Support", "Hero" };
    for (try r.items("sets")) |name| {
        for (categories, 0..) |cat, i| {
            if (name.is(cat)) {
                sets |= @as(u32, 1) << @intCast(i);
                break;
            }
        } else return error.UnknownTowerCategory;
    }
    var result: u64 = 0;
    next: for (rules, 0..) |s, i| {
        if (sets != 0 and s.category & sets == 0) continue;
        if ((try sizes.list()).len > 0 and !try sizes.hasString(s.size())) continue;
        for (blocked) |t| if (std.mem.indexOf(u8, s.name, try t.string()) != null) continue :next;
        result |= @as(u64, 1) << @intCast(i);
    }
    return result;
}

pub fn surface(kind: Text, rule: Node, rules: []const SiteRule) !place.Surface {
    var s = place.Surface{ .types = 0, .allowed = try allowed(rule, rules), .land = json.eq(kind, "land"), .water = json.eq(kind, "water"), .shallow = json.eq(kind, "shallowWater") };
    for (rules, 0..) |r, i| if (r.has(kind)) {
        s.types |= @as(u64, 1) << @intCast(i);
    };
    return s;
}

const Zone = struct {
    source: usize,
    enabled: bool,
    wall: ?track.Wall,
    circles: []const [4]f32,
    kind: Text,
    rule: Node,
    area: track.Area,
    fn first(_: void, l: Zone, r: Zone) bool {
        return if (l.area.height == r.area.height) l.source > r.source else l.area.height > r.area.height;
    }
};

pub const Scene = struct {
    terrain: track.Terrain = .{},
    zones: []const Zone = &.{},

    pub fn surfaces(scene: Scene, a: Allocator, rules: []const SiteRule) ![]const place.Surface {
        const result = try a.alloc(place.Surface, scene.zones.len);
        for (scene.zones, result) |z, *s| s.* = try surface(z.kind, z.rule, rules);
        return result;
    }
};

pub fn load(a: Allocator, geo: Node, terrain: Node) !Scene {
    if (!terrain.exists()) return .{};
    const input = try geo.items("areas");
    const fields = try terrain.list();
    if (input.len != fields.len) return error.MismatchedTerrain;
    var zones: std.ArrayList(Zone) = .empty;
    var walls: std.ArrayList(track.Wall) = .empty;
    var circles: std.ArrayList([4]f32) = .empty;
    const blockers = try geo.items("blockers");
    try circles.ensureTotalCapacity(a, blockers.len);
    var has_counts = false;
    for (input, fields, 0..) |row, rule, i| {
        const h = try rule.read(f32, "height");
        const begin = circles.items.len;
        if (rule.has("blockerCount")) {
            has_counts = true;
            const n = try rule.read(u32, "blockerCount");
            if (n > blockers.len - circles.items.len) return error.MismatchedBlockers;
            for (blockers[circles.items.len..][0..n]) |b| try circles.append(a, .{ try b.read(f32, "x"), try b.read(f32, "y"), h, try b.read(f32, "radius") });
        }
        const enabled = !try row.flag("isDisabled") and !row.get("type").is("removable");
        const local = if (!enabled and rule.has("storedBlockers")) try rule.get("storedBlockers").decode(a, []const [4]f32) else circles.items[begin..];
        const kind = try row.str("type");
        const outer = try ring(a, row.get("points"));
        const vertices = try row.items("holes");
        const holes = try a.alloc(track.Ring, vertices.len);
        for (holes, vertices) |*hole, pts| hole.* = try ring(a, pts);
        var wall: ?track.Wall = null;
        if (try row.flag("isBlocker")) {
            var edges: std.ArrayList([4]f32) = .empty;
            try edges.appendSlice(a, outer.edges);
            for (holes) |hole| try edges.appendSlice(a, hole.edges);
            wall = .{ .height = h, .edges = edges.items };
            if (enabled) try walls.append(a, wall.?);
        }
        try zones.append(a, .{ .source = i, .enabled = enabled, .wall = wall, .circles = local, .kind = kind, .rule = rule, .area = .{ .outer = outer, .holes = holes, .height = h, .track = json.eq(kind, "track"), .ground = json.eq(kind, "land") or json.eq(kind, "track") } });
    }
    if (has_counts and blockers.len != circles.items.len) return error.MismatchedBlockers;
    std.mem.sortUnstable(Zone, zones.items, {}, Zone.first);
    const areas = try a.alloc(track.Area, zones.items.len);
    for (areas, zones.items) |*ar, z| ar.* = if (z.enabled) z.area else @import("../catalog/types/maps.zig").inactive;
    return .{ .terrain = .{ .walls = walls.items, .areas = areas, .circles = circles.items }, .zones = zones.items };
}

/// The bundle reader asks for a row-major placement bitmap before producing
/// its initial snapshot. Use exactly the same surfaces as catalog packing.
pub fn grid(a: Allocator, bytes: Text, out: []u8) !void {
    const data = try Node.parse(a, bytes);
    const scene = try load(a, data.get("geometry"), data.get("terrain"));
    const input = try data.items("rules");
    const rules = try a.alloc(SiteRule, input.len);
    const shapes = try a.alloc(place.Shape, input.len);
    for (input, rules, shapes) |row, *rule, *shape| {
        shape.* = try row.get("footprint").decode(a, place.Shape);
        rule.* = .{ .name = try row.str("name"), .radius = shape.radius, .category = try row.read(u32, "category"), .types = try row.get("types").strings(a) };
    }
    return place.grid(.{ .areas = scene.terrain.areas, .surfaces = try scene.surfaces(a, rules), .shapes = shapes, .points = try json.points(a, data.get("points")), .occupied = try data.get("occupied").decode(a, @FieldType(place.Grid, "occupied")) }, out);
}
