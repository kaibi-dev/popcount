//! Read the same groups and round-scaled layers as combat without stepping
//! or consuming a draw from a match. Times are relative to the round origin.
const std = @import("std");
const graph = @import("../catalog/catalog.zig");
const sim = @import("../sim/match.zig");
const schedule = @import("../sim/schedule.zig");
const line = @import("rollout.zig").line;

const Group = struct {
    bloon: []const u8,
    count: u32,
    first: f32,
    last: f32,
    hp: u32,
    speed: f32,
};

pub fn write(c: *graph.Catalog, seed: ?i32, w: *std.Io.Writer) !void {
    const m = try sim.Match.create(c, seed);
    defer m.destroy();
    const d = m.data();
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch.deinit();
    const a = scratch.allocator();
    for (d.rounds, 0..) |r, i| {
        defer _ = scratch.reset(.retain_capacity);
        const n = d.start + @as(u32, @intCast(i));
        const layers = if (d.progressive) try schedule.scale(a, d.setup.layers, d.info, d.children_first, d.super_tag, n) else d.setup.layers;
        const groups = try a.alloc(Group, r.groups.len);
        var count: u32 = 0;
        for (r.groups, groups) |g, *row| {
            const layer = layers[g.layer];
            row.* = .{ .bloon = d.info[g.layer].name, .count = g.count, .first = if (g.count == 0) 0 else g.time(0), .last = if (g.count == 0) 0 else g.time(g.count - 1), .hp = if (g.hp > 0) g.hp else layer.hp, .speed = layer.speed };
            count += g.count;
        }
        try line(w, .{ .round = n, .seed = seed orelse d.setup.seed, .generated = d.freeplay.first != 0 and n >= d.freeplay.first, .count = count, .cash = r.reward, .popIncome = r.income, .groups = groups });
    }
}
