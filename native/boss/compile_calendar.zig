//! Compile the offline boss preset and its resolved stages.
const std = @import("std");
const model = @import("../catalog/model.zig");
const spec = @import("spec.zig");
const out = @import("../assets/output.zig");
const Table = @import("../ingest/layers.zig").Table;
const calendar = @import("../catalog/types/calendar.zig");
const rounds = calendar.rounds;
const last = calendar.last;
const Stage = calendar.Stage;
const resolve = calendar.resolve;
const Text = []const u8;

pub const Plan = struct {
    models: []const Text = &.{},
    metadata: out.Node = .{},
};

pub fn plan(a: std.mem.Allocator, family: ?spec.Family, elite: bool, first: u32, end: u32) !Plan {
    const boss = family orelse {
        if (elite) return error.MissingBoss;
        return .{};
    };
    if (!boss.main()) return error.UnknownBoss;
    var stages = out.array(a);
    var models: std.ArrayList(Text) = .empty;
    for (rounds, 0..) |round, i| {
        const number = round + 1;
        if (number < first or number > end) continue;
        const name = try std.fmt.allocPrint(a, "{s}{s}{d}", .{ @tagName(boss), if (elite) "Elite" else "", i + 1 });
        const deadline = if (i + 1 == rounds.len) last else rounds[i + 1];
        try models.append(a, name);
        try out.add(a, &stages, .{ .number = number, .deadline = @min(end, deadline), .bloon = name });
    }
    if (models.items.len == 0) return error.NoBossInRoundRange;
    return .{
        .models = models.items,
        .metadata = try out.node(a, .{ .family = @tagName(boss), .elite = elite, .stages = stages }),
    };
}

pub fn compile(t: *const Table, row: out.Node) ![]const Stage {
    if (!row.exists()) return &.{};
    const family = try resolve(try row.str("family"));
    const elite = try row.read(bool, "elite");
    const rows = try row.items("stages");
    if (rows.len == 0 or rows.len > rounds.len) return error.InvalidBossCalendar;
    const stages = try t.a.alloc(Stage, rows.len);
    for (rows, stages) |source, *stage| {
        const layer = try t.index(try source.str("bloon"));
        const index = t.layers[layer].encounter;
        if (index == model.none) return error.InvalidBossCalendar;
        const cfg = &t.encounters.items[index];
        if (cfg.family() != family or cfg.elite != elite) return error.InvalidBossCalendar;
        stage.* = .{ .number = try source.read(u32, "number"), .deadline = try source.read(u32, "deadline"), .layer = layer };
    }
    return stages;
}
