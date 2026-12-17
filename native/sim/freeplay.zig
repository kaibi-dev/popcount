//! FreeplayRoundManager.GetRoundEmissions (12a4c30). Round generation uses
//! its own Park–Miller stream. Neither previewing a round nor forking a match
//! may advance the buffered stream used by towers and projectiles.
const std = @import("std");
const schedule = @import("schedule.zig");
const graph = @import("../catalog/catalog.zig");
const model = @import("../catalog/model.zig");
const Seeded = @import("../core/random.zig").Seeded;
const Group = schedule.Group;
const Round = schedule.Round;
const Allocator = std.mem.Allocator;
const heap = std.heap.page_allocator;

pub const Entry = struct {
    group: Group,
    score: f32,
    bounds: []const [2]u32,

    fn eligible(self: *const Entry, n: u32) bool {
        for (self.bounds) |limits| if (n >= limits[0] and n <= limits[1]) return true;
        return false;
    }

    // FreeplayBloonGroupModel.CalculateScore (13fb1d0). The bundle supplies
    // some scores directly. Otherwise accumulate in emission order, including
    // the original single-precision rounding for every repeated layer.
    pub fn price(g: Group, leak: f32, camo: bool, grow: bool) f32 {
        var scale: f32 = 1;
        if (grow) scale += 0.1;
        if (camo) scale += 0.1;
        var cost: f32 = 0;
        for (0..g.count) |_| cost += leak * scale;
        if (g.count <= 1) return cost;
        const gap = g.time(g.count - 1) * (1.0 / 60.0) / @as(f32, @floatFromInt(g.count));
        return cost * @as(f32, if (gap >= 1) 0.8 else if (gap >= 0.5) 1 else if (gap >= 0.1) 1.1 else if (gap >= 0.08) 1.4 else 1.8);
    }
};

fn allowance(n: u32, draw: f32) f32 {
    var value: f32 = undefined;
    if (n > 100) {
        value = @floatFromInt(n * 4000 - 225000);
    } else {
        const r: f32 = @floatFromInt(n);
        value = std.math.pow(f32, r, 7.7) * 5.0e-11 + std.math.pow(f32, r, 1.75) + 20;
        if (n <= 50) value = value / 160 * (400 - r * 3) * (r * 0.01 + 1) * 0.6;
    }
    if (n > 1) value -= (draw - 0.5) * value;
    return value;
}

pub const Program = struct {
    first: u32 = 0,
    entries: []const Entry = &.{},

    pub fn validate(p: *const Program, count: usize, end: u32) !void {
        if (p.first == 0 and p.entries.len == 0) return;
        if (p.first == 0 or p.first > end or end > 9999 or p.entries.len == 0 or p.entries.len > 65535) return error.InvalidFreeplay;
        for (p.entries) |*q| {
            const g = q.group;
            if (g.layer >= count or g.count == 0 or g.count > model.max_entities or
                g.start < 0 or g.end < g.start or g.end > 1000000 or g.offset != 0 or g.hp != 0 or
                !std.math.isFinite(q.score) or q.score <= 0 or q.bounds.len == 0) return error.InvalidFreeplay;
            for (q.bounds) |v| if (v[0] > v[1]) return error.InvalidFreeplay;
        }
    }

    pub fn fill(p: *const Program, a: Allocator, start: u32, rounds: []Round, seed: i32) !void {
        if (p.first == 0) return;
        const indices = try a.alloc(u16, p.entries.len);
        defer a.free(indices);
        for (rounds, 0..) |*r, i| {
            const n = start + @as(u32, @intCast(i));
            if (n < p.first) continue;
            r.groups = try p.select(a, n, seed, indices);
        }
    }

    fn select(p: *const Program, a: Allocator, n: u32, seed: i32, order: []u16) ![]const Group {
        var random = Seeded.init(seed +% @as(i32, @intCast(n)));
        for (order, 0..) |*id, i| id.* = @intCast(i);
        // ShuffleInPlace<T> (1c2cb10) uses Range(i, Count) for every index,
        // even the final singleton. Filtering before shuffling changes the draw.
        for (order, 0..) |*id, i| {
            const j = random.range(@intCast(i), @intCast(order.len));
            std.mem.swap(u16, id, &order[j]);
        }
        var budget = allowance(n, random.single());
        var result: std.ArrayList(Group) = .empty;
        var offset: f32 = 0;
        var total: usize = 0;
        for (order) |id| {
            const entry = &p.entries[id];
            if (entry.score > budget or !entry.eligible(n)) continue;
            var g = entry.group;
            total += g.count;
            if (total > model.max_entities) return error.InvalidSchedule;
            g.offset = offset;
            offset = g.time(g.count - 1);
            if (offset > 1000000) return error.InvalidSchedule;
            try result.append(a, g);
            budget -= entry.score;
        }
        return result.items;
    }
};

// A catalog already has the preview for its default seed. A different
// episode seed gets an immutable round table shared only by its forks.
// The catalog outlives every such view through the match's own reference.
pub const Preview = struct {
    data: graph.Definition,
    arena: std.heap.ArenaAllocator,
    refs: std.atomic.Value(usize) = .init(1),

    pub fn create(d: *const graph.Definition, seed: ?i32) !?*Preview {
        if (d.freeplay.first == 0 or seed == null or seed.? == d.setup.seed) return null;
        const self = try heap.create(Preview);
        self.* = .{ .data = d.*, .arena = .init(heap) };
        errdefer self.release();
        const a = self.arena.allocator();
        const rounds = try a.dupe(Round, d.rounds);
        try d.freeplay.fill(a, d.start, rounds, seed.?);
        self.data.rounds = rounds;
        self.data.setup.seed = seed.?;
        return self;
    }

    pub fn retain(self: *Preview) void {
        _ = self.refs.fetchAdd(1, .monotonic);
    }

    pub fn release(self: *Preview) void {
        if (self.refs.fetchSub(1, .acq_rel) == 1) {
            self.arena.deinit();
            heap.destroy(self);
        }
    }
};
