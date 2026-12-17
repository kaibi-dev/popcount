//! Independent mixed-layer workload used by the local catalog sweep.
//! Placement, upgrades and combat still go through the regular match.
const std = @import("std");
const Match = @import("../sim/match.zig").Match;
const model = @import("../catalog/model.zig");

pub fn prepare(m: *Match) !void {
    if (m.active or m.towers.items.len != 0 or m.phase != .playing) return error.ExpectedEmptyMatch;
    m.cash = 1e9;
}

pub fn wave(m: *Match, distance: f32, indices: []const u32) !void {
    if (m.active or m.towers.items.len == 0 or indices.len == 0 or indices.len > 256 or !std.math.isFinite(distance)) return error.InvalidProbe;
    for (indices) |i| if (i >= m.data().info.len) return error.InvalidProbe;
    const id = m.data().split.lanes[0];
    const path = m.data().setup.paths[id];
    if (distance < 0 or distance > path.length) return error.InvalidProbe;
    const cache = m.catalog.caches[id];
    const p = path.point(cache, distance);
    if (@abs(p.x) <= 150 and @abs(p.y) <= 116) {
        m.cursor = p;
        if (m.towers.items[0].mode == .TargetSelectedPoint) m.towers.items[0].pointer.point = p;
    }
    try m.start();
    const w = &m.world.?;
    // A probe replaces the entire schedule with a single synthetic wave.
    m.overlap = .{};
    w.overlap = null;
    w.data.schedule = &.{};
    w.shield = 1e7;
    m.shield = w.shield;
    const paths = try w.alloc.dupe(@import("../core/track.zig").Path, w.data.paths);
    for (paths, 0..) |*q, i| q.active = i == id;
    w.data.paths = paths;
    for (indices, 0..) |index, i| {
        const layer = w.data.layers[index];
        var b = @import("../bloons/bloon.zig").spawn(w, model.Spawn{ .layer = index, .path = id, .frame = 0, .hp = layer.hp });
        b.distance = @max(b.distance, distance - @as(f32, @floatFromInt(4 * i)));
        b.pos = path.point(cache, b.distance);
        if (layer.circles.len > 0) b.orient(path.heading(b.distance));
        b.affect(path, layer);
        try w.bloons.append(w.alloc, b);
        try @import("../sim/round.zig").onSpawn(w, w.bloons.items.len - 1);
    }
    m.next_bloon = w.next_bloon;
    m.next_shot = w.next_shot;
}

// Only the mixed-layer workload bypasses initial cooldowns. Each activation
// is prepared separately because a linked cooldown can reset its peer.
pub fn activate(m: *Match, a: std.mem.Allocator) ![]const []const u8 {
    return activateForm(m, a, false);
}

pub fn activateForm(m: *Match, a: std.mem.Allocator, current: bool) ![]const []const u8 {
    if (!m.active or m.towers.items.len == 0 or m.frame != 0) return error.InvalidProbe;
    const owner = m.towers.items[0].id;
    var used: std.ArrayList([]const u8) = .empty;
    // Sacrifices can promote a hero and change its slot list mid-probe.
    var ids: std.ArrayList(i64) = .empty;
    for (m.abilities.slots.items) |*s| if (s.owner == owner and s.spec.passive.len == 0 and s.spec.supported()) {
        try ids.append(a, s.id);
    };
    // Casting Transform first makes all form-specific actions unavailable.
    // For paired forms the sweep visits both profiles independently.
    if (current and ids.items.len > 1) std.mem.reverse(i64, ids.items);
    if (m.corvus != null) for (ids.items, 0..) |id, i| {
        if (m.abilities.get(id).?.effect(.shift) == null) continue;
        std.mem.swap(i64, &ids.items[i], &ids.items[ids.items.len - 1]);
        break;
    };
    for (ids.items) |id| {
        const s = m.abilities.get(id) orelse continue;
        s.timer.remaining = 0;
        m.dirty = true;
        if (!s.usable(m)) continue;
        var q = @import("../sim/match.zig").Action{ .op = @backingInt(@import("../sim/match.zig").Op.ability), .id = s.id };
        if (s.effect(.sequence)) |e| {
            var distance = std.math.inf(f32);
            for (m.catalog.grid[m.tower(owner).?.shop]) |site| {
                if (@import("../towers/engineer.zig").site(e.sequence, m, s.sequence, site.pos) == null) continue;
                const d = site.pos.sub(m.cursor orelse m.tower(owner).?.pos).len2();
                if (d >= distance) continue;
                q.pos = site.pos;
                q.points = 1;
                distance = d;
            }
            if (q.points == 0) continue;
        }
        if (s.effect(.carpet) != null) {
            const point = m.cursor orelse @import("../core/track.zig").Vec{};
            q.points = 2;
            q.pos = .{ .x = @max(-150, point.x - 80), .y = point.y };
            q.second = .{ .x = @min(150, point.x + 80), .y = point.y };
        }
        if (s.effect(.deployCargo) != null) {
            const carrier = m.tower(owner).?;
            const target = @import("../towers/air/door_gunner.zig").cargo(m, carrier) orelse continue;
            for (m.catalog.grid[target.shop]) |site| {
                if (@import("../towers/air/door_gunner.zig").site(m, carrier, site.pos) == null) continue;
                q.pos = site.pos;
                q.points = 1;
                break;
            } else continue;
        }
        if (s.effect(.shift) != null or s.effect(.mine) != null or s.effect(.comortarated) != null) {
            q.points = 1;
            q.pos = m.tower(owner).?.pos;
        }
        if (s.needsTower()) {
            for (m.towers.items) |*target| if (s.accepts(m, target)) {
                q.target = target.id;
                if (s.effect(.redeploy) != null) {
                    q.points = 1;
                    q.pos = target.pos;
                }
                break;
            };
            if (q.target < 0) continue;
        }
        const name = s.spec.name;
        try m.apply(q);
        try used.append(a, name);
    }
    return used.items;
}
