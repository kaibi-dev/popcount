//! Build physical paths in map order. Splitters refer to those paths in spawn
//! order and may assign a single lane more than one turn.
const std = @import("std");
const track = @import("../core/track.zig");
const Splitter = @import("../catalog/types/schedule.zig").Splitter;
const json = @import("json.zig");
const digest = @import("digest.zig").digest;
const Allocator = std.mem.Allocator;
const Text = json.Text;
const Node = json.Node;
const Vec = track.Vec;
const interval = track.interval;

pub const Routes = struct {
    paths: []const track.Path,
    caches: []const track.Cache,
    lanes: []const Text,
    point_ids: []const []const Text,
    centers: []const Vec,
    points: []const Vec,
    split: Splitter,
};

pub fn load(a: Allocator, geometry: Node, spec: Node) !Routes {
    const lanes = try geometry.items("paths");
    const boss_spawn = try spec.value(f32, "bossSpawn", 40);
    if (!(boss_spawn >= 0 and boss_spawn <= 50000)) return error.InvalidBossDistance;
    const inputs = try spec.items("paths");
    if (lanes.len == 0 or inputs.len == 0 or lanes.len > 1024 or inputs.len > 65536) return error.InvalidRoute;
    var definitions: std.StringHashMapUnmanaged(Node) = .empty;
    const linked = try spec.items("linked");
    if (linked.len > lanes.len) return error.InvalidRoute;
    for ([_][]const Node{ inputs, linked }) |group| for (group) |r| {
        const key = try r.str("pathId");
        const item = try definitions.getOrPut(a, key);
        if (item.found_existing) {
            if (!json.eq(try digest(a, r), try digest(a, item.value_ptr.*))) return error.ConflictingRoutes;
        } else item.value_ptr.* = r;
    };
    var seen: std.StringHashMapUnmanaged(u32) = .empty;
    var declared: std.StringHashMapUnmanaged(void) = .empty;
    var names: std.ArrayList(Text) = .empty;
    var paths: std.ArrayList(track.Path) = .empty;
    var point_ids: std.ArrayList([]const Text) = .empty;
    var caches: std.ArrayList(track.Cache) = .empty;
    var centers: std.ArrayList(Vec) = .empty;
    var all: std.ArrayList(Vec) = .empty;
    var samples_left: usize = 16000000;
    for (lanes) |lane| {
        const name = try lane.str("pathId");
        if ((try declared.getOrPut(a, name)).found_existing) return error.DuplicateLane;
        const points = try json.points(a, lane.get("points"));
        try all.appendSlice(a, points);
        const route = definitions.get(name) orelse continue;
        try seen.put(a, name, @intCast(paths.items.len));
        var p = track.Path{ .length = try lane.read(f32, "length"), .spawn = try route.read(f32, "spawnDist"), .leak = try route.read(f32, "leakDist") };
        if (p.spawn < 0 or p.leak <= p.spawn or p.leak > p.length or p.length > 1e6 or points.len < 2 or points.len > 100000) return error.InvalidRoute;
        const cache = try loadCache(a, &p, lane, points, route, &samples_left);
        p.boss_spawn = boss_spawn;
        p.enabled = try route.value(bool, "isActive", true);
        p.hidden = try route.value(bool, "isHidden", try lane.value(bool, "isHidden", false));
        p.active = p.enabled;
        if (caches.items.len > 0 and (caches.items[0].count == 0) != (cache.count == 0)) return error.IncompletePathCaches;
        try names.append(a, name);
        try paths.append(a, p);
        const ids = try a.alloc(Text, p.effects.len);
        for (try route.items("effects"), 0..) |row, i| {
            if (i >= ids.len) return error.InvalidPathEffects;
            ids[i] = try (try row.at(0)).string();
        }
        try point_ids.append(a, ids);
        try caches.append(a, cache);
        var from: f32 = 0;
        while (from < p.length) : (from += 7) {
            const mid = (from + @min(from + 7, p.length)) * 0.5;
            try centers.append(a, if (cache.count != 0) cache.sample(mid) else p.point(cache, mid));
        }
    }
    const indices = try a.alloc(u32, inputs.len);
    for (inputs, indices) |r, *i| i.* = seen.get(try r.str("pathId")) orelse return error.UnknownLane;
    if (definitions.count() != seen.count()) return error.UnknownLane;
    var split = Splitter{ .lanes = indices, .switchable = try spec.flag("switchable") };
    for (paths.items, names.items) |*p, name| {
        const r = definitions.get(name).?;
        p.previous = try branches(a, &seen, try r.items("previous"));
        p.next = try branches(a, &seen, try r.items("next"));
        if (p.previous.len > 0) p.spawn = 0;
        if (p.next.len > 0) p.leak = p.length;
        if (p.previous.len + p.next.len > 0) split.connected = true;
    }
    if (split.connected) try track.calculateLengths(a, paths.items);
    if (spec.has("bossOverride")) {
        split.boss_override = seen.get(try spec.str("bossOverride")) orelse return error.UnknownBossLane;
    }
    const bosses = try spec.items("bossTags");
    if (bosses.len != 0) {
        if (bosses.len > paths.items.len) return error.InvalidRoute;
        const ids = try a.alloc(u32, bosses.len);
        for (ids, bosses) |*lane, ref| lane.* = seen.get(try ref.string()) orelse return error.UnknownBossLane;
        split.boss_tags = ids;
    }
    if (spec.get("type").is("AlternateRound")) {
        split.period = @max(1, try spec.read(u32, "roundsPerPath"));
        split.offset = try spec.read(u32, "currentRoundOffset");
        split.stop = try spec.read(bool, "doesNotLoop");
    } else if (spec.get("type").is("AlternateRoundMultiPath")) {
        split.groups = try spec.get("groups").decode(a, []const u32);
        if (split.groups.len == 0) return error.InvalidRoundGroup;
    } else if (spec.get("type").is("MoabOnly")) {
        split.moab = try spec.get("moab").decode(a, []const bool);
        if (split.moab.len == 0) return error.InvalidRoute;
    } else if (spec.get("type").is("Rule")) {
        if (spec.has("prime")) split.prime = seen.get(try spec.str("prime")) orelse return error.UnknownLane;
    } else if (!spec.get("type").is("AlternateBloons")) return error.UnsupportedSplitter;
    try split.validate(paths.items.len);
    return .{ .paths = paths.items, .caches = caches.items, .lanes = names.items, .point_ids = point_ids.items, .centers = centers.items, .points = all.items, .split = split };
}

fn branches(a: Allocator, seen: *const std.StringHashMapUnmanaged(u32), list: []const Node) ![]const track.Branch {
    if (list.len > 1024) return error.InvalidRoute;
    const choices = try a.alloc(track.Branch, list.len);
    for (choices, list) |*choice, row| {
        const id = seen.get(try row.str("name")) orelse return error.UnknownLane;
        choice.* = try row.record(a, track.Branch, .{ .id = id });
    }
    return choices;
}

fn loadCache(a: Allocator, p: *track.Path, lane: Node, points: []const Vec, r: Node, left: *usize) !track.Cache {
    const rebuild = try r.flag("rebuild");
    if (!rebuild and !r.has("samples")) {
        var segments: std.ArrayList([5]f64) = .empty;
        var total: f64 = 0;
        const rows = try lane.items("points");
        for (rows[0 .. rows.len - 1], rows[1..]) |v, w| {
            const x = try (try v.at(0)).number(f64);
            const y = try (try v.at(1)).number(f64);
            const dx = try (try w.at(0)).number(f64) - x;
            const dy = try (try w.at(1)).number(f64) - y;
            const len = std.math.hypot(dx, dy);
            if (len == 0) continue;
            total += len;
            try segments.append(a, .{ x, y, dx / len, dy / len, total });
        }
        if (total == 0 or !std.math.isFinite(total)) return error.InvalidRoute;
        p.segments = segments.items;
        p.scale = total / p.length;
        return .{ .points = &.{}, .count = 0, .heights = null, .height_count = 0 };
    }
    const heights = if (r.get("heights").exists()) try r.get("heights").decode(a, []const f32) else &.{};
    const angles = try a.alloc(f32, points.len - 1);
    const marks = try distances(a, points, heights, angles);
    p.bends = marks;
    p.angles = angles;
    const buffs = try r.items("effects");
    if (buffs.len != 0) {
        if (buffs.len != points.len) return error.InvalidPathEffects;
        const effects = try a.alloc(track.Effect, buffs.len);
        for (buffs, effects) |row, *e| {
            if ((try row.list()).len != 7) return error.InvalidPathEffects;
            e.* = .{ .scale = try (try row.at(1)).number(f32), .moab_scale = try (try row.at(2)).number(f32), .no_target = try (try row.at(6)).scalar(bool), .immune = try (try row.at(3)).scalar(bool), .moab_immune = try (try row.at(4)).scalar(bool), .speed = try (try row.at(5)).number(f32) };
            if (e.speed < 0 or e.speed > 1000) return error.InvalidPathEffects;
        }
        p.effects = effects;
    }
    if (!rebuild) {
        const n = (try r.items("samples")).len;
        if (try r.read(f32, "length") != p.length or n > 5000001 or n > left.* or @as(f32, @floatFromInt(n)) <= p.leak / interval) return error.InvalidCache;
        left.* -= n;
        return .{ .points = (try json.points(a, r.get("samples"))).ptr, .count = @intCast(n), .heights = null, .height_count = 0 };
    }
    if (r.has("samples") or marks[marks.len - 1] != p.length) return error.InvalidCache;
    const n: usize = @intFromFloat(p.length / interval);
    if (n == 0 or n > 5000000 or n + 1 > left.*) return error.InvalidCache;
    left.* -= n + 1;
    const out = try a.alloc(Vec, n + 1);
    const z = try a.alloc(f32, if (heights.len != 0) n + 1 else 0);
    const bounds = try sample(points, heights, marks, n, out, z);
    const entrance = try endpoint(marks, try r.value(?u32, "spawnMark", null), bounds[0]);
    const exit = try endpoint(marks, try r.value(?u32, "leakMark", null), bounds[1]);
    if (entrance != p.spawn or exit != p.leak) return error.CacheDimensionMismatch;
    out[n] = out[n - 1];
    if (z.len > 0) z[n] = z[n - 1];
    return .{ .points = out.ptr, .count = @intCast(out.len), .heights = if (z.len > 0) z.ptr else null, .height_count = @intCast(z.len) };
}

pub fn distances(a: Allocator, points: []const Vec, heights: []const f32, angles: []f32) ![]const f32 {
    if (points.len < 2 or points.len > 100000) return error.InvalidRoute;
    if (heights.len != 0 and heights.len != points.len) return error.InvalidHeights;
    const marks = try a.alloc(f32, points.len);
    marks[0] = 0;
    for (0..points.len - 1) |i| {
        const delta = points[i + 1].sub(points[i]);
        const dz = if (heights.len > 0) heights[i + 1] - heights[i] else 0;
        marks[i + 1] = marks[i] + @sqrt(delta.len2() + dz * dz);
        if (angles.len != 0) angles[i] = @as(f32, @floatCast(std.math.atan2(@as(f64, delta.x), @as(f64, delta.y)))) * track.degrees;
    }
    return marks;
}

fn sample(points: []const Vec, heights: []const f32, marks: []const f32, n: usize, out: []Vec, z: []f32) ![2]f32 {
    var first: ?f32 = null;
    var last: f32 = 0;
    var edge: usize = 1;
    for (0..n) |i| {
        const d = @as(f32, @floatFromInt(i)) * interval;
        while (edge + 1 < marks.len and d >= marks[edge]) edge += 1;
        const span = marks[edge] - marks[edge - 1];
        if (span <= 0) return error.InvalidRoute;
        const t = (d - marks[edge - 1]) / span;
        const v = points[edge - 1].scaled(1 - t).add(points[edge].scaled(t));
        if (out.len > 0) out[i] = v;
        if (z.len > 0) z[i] = heights[edge - 1] * (1 - t) + heights[edge] * t;
        if (@abs(v.x) <= 150 and @abs(v.y) <= 116) {
            if (first == null) first = d;
            last = d;
        }
    }
    if (first == null or last <= first.?) return error.PathOutsideMap;
    return .{ first.?, last };
}

/// The scene reader only needs length and the first and last in-bounds
/// distances. Skip allocating sample buffers until a catalog is compiled.
pub fn measure(a: Allocator, bytes: Text) ![3]f32 {
    const raw = try Node.parse(a, bytes);
    const points = try json.points(a, raw.get("points"));
    const heights: []const f32 = if (raw.get("heights").exists()) try raw.get("heights").decode(a, []const f32) else &.{};
    return dimensions(a, points, heights);
}

fn endpoint(marks: []const f32, index: ?u32, fallback: f32) !f32 {
    const i = index orelse return fallback;
    if (i >= marks.len) return error.InvalidRoute;
    return marks[i];
}

pub fn dimensions(a: Allocator, points: []const Vec, heights: []const f32) ![3]f32 {
    return dimensionsAt(a, points, heights, null, null);
}

pub fn dimensionsAt(a: Allocator, points: []const Vec, heights: []const f32, entrance: ?u32, exit: ?u32) ![3]f32 {
    const marks = try distances(a, points, heights, &.{});
    const length = marks[marks.len - 1];
    if (!std.math.isFinite(length) or length < interval or length > 50000) return error.InvalidCache;
    const bounds = try sample(points, heights, marks, @intFromFloat(length / interval), &.{}, &.{});
    return .{ length, try endpoint(marks, entrance, bounds[0]), try endpoint(marks, exit, bounds[1]) };
}
