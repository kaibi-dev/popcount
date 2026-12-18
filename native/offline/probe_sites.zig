//! Deterministic sites for the mixed-layer workload. Contributor order matters
//! because Beast Handler merge checks are terrain and range dependent.
const std = @import("std");
const graph = @import("../catalog/catalog.zig");
const Vec = @import("../core/track.zig").Vec;
const Allocator = std.mem.Allocator;
const Match = @import("../sim/match.zig").Match;
const Op = @import("../sim/match.zig").Op;

fn distSquared(a: Vec, b: Vec) f64 {
    const dx = @as(f64, a.x) - b.x;
    const dy = @as(f64, a.y) - b.y;
    return dx * dx + dy * dy;
}

const Ranked = struct {
    pos: Vec,
    score: f64,
    fn closer(_: void, a: Ranked, b: Ranked) bool {
        return a.score < b.score;
    }
};

pub const Sites = struct {
    pos: Vec,
    distance: f32,
    helpers: [3][]const Ranked = @splat(&.{}),

    pub fn select(c: *graph.Catalog, id: u32, alloc: Allocator) !Sites {
        const d = &c.data;
        const item = d.shop[id];
        const handler = std.mem.eql(u8, item.name, "BeastHandler");
        var points = try std.ArrayList(Ranked).initCapacity(alloc, c.grid[id].len);
        for (c.grid[id]) |q| {
            if (q.valid) points.appendAssumeCapacity(.{ .pos = q.pos, .score = std.math.inf(f64) });
        }
        if (points.items.len == 0) return error.NoValidSites;
        var result = Sites{ .pos = points.items[0].pos, .distance = 0 };
        var candidates: []const Ranked = points.items;
        if (handler) {
            const water = try alloc.dupe(Ranked, points.items);
            for (d.shop, c.grid) |s, grid| {
                if (!std.mem.eql(u8, s.name, "MonkeySub") and !std.mem.eql(u8, s.name, "MonkeyBuccaneer")) continue;
                for (grid) |q| {
                    if (!q.valid) continue;
                    for (water) |*p| p.score = @min(p.score, distSquared(p.pos, q.pos));
                }
            }
            std.mem.sort(Ranked, water, {}, Ranked.closer);
            const birds = try alloc.dupe(Ranked, points.items);
            for (d.setup.paths, c.caches) |lane, cache| {
                var start: f32 = 0;
                while (start < lane.length) : (start += 7) {
                    const middle = (start + @min(start + 7, lane.length)) * 0.5;
                    const center = if (cache.count > 0) cache.sample(middle) else lane.point(cache, middle);
                    for (birds) |*p| p.score = @min(p.score, distSquared(p.pos, center));
                }
            }
            std.mem.sort(Ranked, birds, {}, Ranked.closer);
            result.helpers = .{ water, points.items, birds };
            candidates = water[0..@min(8, water.len)];
        }
        const lane = d.split.lanes[0];
        const path = d.setup.paths[lane];
        const cache = c.caches[lane];
        const reach: f64 = if (handler) 60 else @min(d.profiles[item.base].range, 60);
        const first = @trunc(path.spawn) + 1;
        const end = @trunc(path.leak);
        // All candidates use the same cursor sequence. Store the original
        // f32 cursor with each sample to retain nearest-point tie breaking.
        const Sample = struct { pos: Vec, distance: f32 };
        var samples: std.ArrayList(Sample) = .empty;
        defer samples.deinit(alloc);
        var cursor = if (first < end) first else path.spawn;
        while (true) {
            try samples.append(alloc, .{ .pos = path.point(cache, cursor), .distance = cursor });
            cursor += 6;
            if (cursor >= end) break;
        }
        var best: u32 = 0;
        var near = std.math.inf(f64);
        for (candidates) |q| {
            var count: u32 = 0;
            var nearest = std.math.inf(f64);
            var at: f32 = 0;
            for (samples.items) |sample| {
                const dist = distSquared(q.pos, sample.pos);
                count += @intFromBool(dist <= reach * reach);
                if (dist < nearest) {
                    nearest = dist;
                    at = sample.distance;
                }
            }
            if (count > best or (count == best and nearest < near)) {
                best = count;
                near = nearest;
                result.pos = q.pos;
                result.distance = at;
            }
        }
        return result;
    }

    fn addFarm(m: *Match, id: u32, center: Vec, radius: f32) !void {
        var selected: ?Vec = null;
        var best = @as(f64, radius) * radius;
        for (m.catalog.grid[id]) |q| {
            if (!q.valid) continue;
            const dist = distSquared(q.pos, center);
            if (dist >= best or m.location(id, q.pos, -1) == null) continue;
            best = dist;
            selected = q.pos;
        }
        try m.apply(.{ .op = @backingInt(Op.place), .shop = id, .pos = selected orelse return error.NoFarmSite });
    }

    fn contributor(m: *Match, shop: u32) !void {
        for (m.catalog.grid[shop]) |q| {
            if (q.valid and m.location(shop, q.pos, -1) != null) {
                return m.apply(.{ .op = @backingInt(Op.place), .shop = shop, .pos = q.pos });
            }
        }
        // The policy grid can miss legal positions on a small island.
        var y: f32 = -114;
        while (y <= 114) : (y += 2) {
            var x: f32 = -148;
            while (x <= 148) : (x += 2) {
                const pos = Vec{ .x = x, .y = y };
                if (m.location(shop, pos, -1) != null) return m.apply(.{ .op = @backingInt(Op.place), .shop = shop, .pos = pos });
            }
        }
        return error.NoContributorSite;
    }

    pub fn ascend(m: *Match, investment: u32) !void {
        const shop = m.towers.items[0].shop;
        const id = m.towers.items[0].id;
        for (0..3) |path| {
            if (path != 0) try contributor(m, shop);
            const target = m.towers.items[m.towers.items.len - 1].id;
            for (0..5) |_| try m.apply(.{ .op = @backingInt(Op.upgrade), .id = target, .path = @intCast(path) });
            if (path < 2 and @import("../towers/paragon.zig").offer(m, &m.towers.items[0]) != null) return error.EarlyParagonOffer;
        }
        const q = m.data().shop[shop].paragon.?;
        const cash = m.cash;
        try m.apply(.{ .op = @backingInt(Op.paragon), .id = id, .path = investment });
        const t = m.tower(id) orelse return error.LostTower;
        if (t.profile != q.next or t.paragon == null or m.towers.items.len != 1) return error.WrongParagon;
        if (m.cash != cash - (@as(f64, q.cost) + @as(f64, @floatFromInt(investment)))) return error.WrongInvestment;
        try m.advance(t.paragon.?.ready - m.tick, false);
        // Paragon Overclock rejects its own owner. Provide a real, eligible
        // tower in the synthetic scene so the activation is exercised.
        if (std.mem.eql(u8, m.data().shop[shop].name, "EngineerMonkey")) {
            for (m.data().shop, 0..) |entry, i| {
                if (!std.mem.eql(u8, entry.name, "DartMonkey")) continue;
                try contributor(m, @intCast(i));
                break;
            }
        }
    }

    pub fn upgrade(s: Sites, m: *Match, path: u32, next: u32) !void {
        const root = &m.towers.items[0];
        const key = root.id;
        const shop = root.shop;
        if (m.profile(root).hero != null) {
            try m.apply(.{ .op = @backingInt(Op.level), .id = key });
            if (m.towers.items[0].profile != next) return error.WrongProfile;
            return;
        }
        const tier = root.tiers[path];
        if (m.profile(root).support.absorb) |spec| {
            if (path == spec.path) try addFarm(m, spec.shop, root.pos, root.range);
        }
        // Adding a contributor can move the backing tower array.
        if (tier > 0) for (s.helpers[path]) |q| {
            if (m.upgradeOffer(&m.towers.items[0], path) != null) break;
            if (m.location(shop, q.pos, -1) == null) continue;
            try m.apply(.{ .op = @backingInt(Op.place), .shop = shop, .pos = q.pos });
            const other = &m.towers.items[m.towers.items.len - 1];
            const id = other.id;
            if (m.upgradeOffer(other, path) == null) {
                try m.apply(.{ .op = @backingInt(Op.sell), .id = id });
                continue;
            }
            for (0..tier) |_| try m.apply(.{ .op = @backingInt(Op.upgrade), .id = id, .path = path });
            try m.apply(.{ .op = @backingInt(Op.merge), .id = id, .path = path, .target = key });
        };
        try m.apply(.{ .op = @backingInt(Op.upgrade), .id = key, .path = path });
        const t = m.tower(key) orelse return error.MissingTower;
        if (t.profile != next) return error.WrongUpgrade;
    }
};
