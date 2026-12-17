//! Explicit solo scenarios use the same frame-based groups as assembled
//! previews. Replacing authored rounds leaves their income and rewards intact.
const std = @import("std");
const out = @import("output.zig");
const Waves = @import("rules.zig").Waves;
const limit = @import("../catalog/model.zig").max_entities;

const Group = struct { bloon: out.Text, count: u32, start: f32, end: f32 };
const Round = struct { round: u32, groups: []const Group };

pub fn apply(a: std.mem.Allocator, waves: *Waves, overrides: out.Node) !void {
    const rows = try std.json.parseFromValueLeaky([]const Round, a, overrides.v, .{});
    if (rows.len == 0) return error.EmptyWaveOverrides;
    const first = try (try waves.rounds.at(0)).read(u32, "round");
    const rounds = waves.rounds.v.array.items;
    const generated = try waves.freeplay.value(u32, "first", std.math.maxInt(u32));
    var seen: std.AutoHashMapUnmanaged(u32, void) = .empty;
    for (rows) |row| {
        if (row.round < first or row.round - first >= rounds.len) return error.WaveOutsideSelection;
        // Freeplay generates a new schedule on reset and cannot preserve edits.
        if (row.round >= generated) return error.ProceduralWaveOverride;
        if ((try seen.getOrPut(a, row.round)).found_existing) return error.DuplicateWaveOverride;
        if (row.groups.len == 0) return error.EmptyWave;
        var left: usize = limit;
        for (row.groups) |group| {
            if (group.bloon.len == 0 or group.count == 0 or group.count > left or
                !(group.start >= 0 and group.end >= group.start and group.end <= 1000000))
                return error.InvalidWaveGroup;
            left -= group.count;
        }
        rounds[row.round - first] = (try out.node(a, row)).v;
    }
}
