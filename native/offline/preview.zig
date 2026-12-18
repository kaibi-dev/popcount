//! Read the same groups and round-scaled layers as combat without stepping
//! or consuming a draw from a match. Times are relative to the round origin.
const std = @import("std");
const graph = @import("../catalog/catalog.zig");
const rounds = @import("../catalog/rounds.zig");
const line = @import("../core/jsonl.zig").line;

const Group = struct {
    bloon: []const u8,
    count: u32,
    first: f32,
    last: f32,
    hp: u32,
    speed: f32,
};

pub fn write(c: *graph.Catalog, seed: ?i32, w: *std.Io.Writer) !void {
    const d = &c.data;
    // Match.reset uses the same generated groups. A preview needs only
    // these immutable rounds, not tower state or a mutable map.
    var generated = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer generated.deinit();
    const table = if (d.freeplay.first != 0 and seed != null and seed.? != d.setup.seed) blk: {
        const a = generated.allocator();
        const table = try a.dupe(@import("../catalog/types/schedule.zig").Round, d.rounds);
        try rounds.fill(&d.freeplay, a, d.start, table, seed.?);
        break :blk table;
    } else d.rounds;
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch.deinit();
    const a = scratch.allocator();
    for (table, 0..) |r, i| {
        defer _ = scratch.reset(.retain_capacity);
        const n = d.start + @as(u32, @intCast(i));
        const layers = if (d.progressive) try rounds.scale(a, d.setup.layers, d.info, d.children_first, d.super_tag, n) else d.setup.layers;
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

pub fn command(init: std.process.Init, args: []const [:0]const u8, w: *std.Io.Writer) !void {
    const waves = std.mem.eql(u8, args[1], "waves");
    if (args.len != 3 and !(waves and args.len == 4)) return error.InvalidArguments;
    const c = blk: {
        const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, args[2], std.heap.page_allocator, .limited(512 * 1024 * 1024));
        defer std.heap.page_allocator.free(bytes);
        break :blk try @import("../catalog/archive.zig").open(bytes);
    };
    defer c.release();
    if (waves) {
        try write(c, if (args.len == 4) try std.fmt.parseInt(i32, args[3], 10) else null, w);
    } else {
        const d = &c.data;
        var upgrades: usize = 0;
        var abilities: usize = 0;
        var gaps: usize = 0;
        for (d.profiles) |*p| {
            upgrades += p.upgrades.len;
            abilities += p.abilities.len;
            gaps += @intFromBool(p.remaining.len != 0);
        }
        try line(w, .{
            .map = d.map,
            .mode = d.mode,
            .snapshot = d.snapshot_hash,
            .models = d.models_hash,
            .start = d.start,
            .end = d.end,
            .rounds = d.rounds.len,
            .firstGeneratedRound = if (d.freeplay.first == 0) null else d.freeplay.first,
            .paths = d.lanes,
            .towers = d.shop.len,
            .profiles = d.profiles.len,
            .upgrades = upgrades,
            .abilities = abilities,
            .layers = d.info.len,
            .profilesWithGaps = gaps,
        });
    }
    try w.flush();
}
