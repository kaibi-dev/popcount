//! Spawner.AddEmissions uses absolute single-precision time and stable group order.
const std = @import("std");
const specs = @import("../catalog/types/schedule.zig");
const model = @import("../catalog/model.zig");
const track = @import("../core/track.zig");
const Allocator = std.mem.Allocator;
const Layer = model.Layer;
pub const Group = specs.Group;
pub const Round = specs.Round;
pub const Splitter = specs.Splitter;

pub const Schedule = struct {
    entries: []const model.Spawn = &.{},
    duration: u32 = 0,
    first: u32 = 0,

    fn earlier(_: void, a: model.Spawn, b: model.Spawn) bool {
        return a.frame < b.frame;
    }

    // At large ticks more than one integer maps to the same float.
    fn firstDue(tick: u32, t: f32) !u32 {
        const due = @as(f32, @floatFromInt(tick)) + t;
        const hi = @min(0x7fffffff, tick + model.max_frames);
        if (tick >= hi or due > @as(f32, @floatFromInt(hi))) return error.ClockLimit;
        if (due < 16777216) return @max(1, @as(u32, @intFromFloat(@max(0, @ceil(due)))) -| tick);
        var lo = tick + 1;
        var last: u32 = hi;
        while (lo < last) {
            const mid = lo + (last - lo) / 2;
            if (@as(f32, @floatFromInt(mid)) < due) lo = mid + 1 else last = mid;
        }
        return lo - tick;
    }

    pub fn build(alloc: Allocator, splitter: Splitter, paths: []const track.Path, layers: []const Layer, number: u32, groups: []const Group, tick: u32) !Schedule {
        var count: usize = 0;
        for (groups) |g| {
            count += g.count;
            if (count > model.max_entities or g.layer >= layers.len or g.start > g.end or
                g.start < -1000000 or g.end > 1000000 or g.end < 0) return error.InvalidSchedule;
        }
        const entries = try alloc.alloc(model.Spawn, count);
        var index: usize = 0;
        var emission: usize = 0;
        var last: f32 = 0;
        for (groups) |g| {
            for (0..g.count) |j| {
                const t = g.time(@intCast(j));
                const layer = &layers[g.layer];
                entries[index] = .{
                    .frame = try firstDue(tick, t),
                    .path = if (layer.is_boss) splitter.bossLane(paths, layer.moab) else splitter.route(paths, number, emission, layer.moab),
                    .layer = g.layer,
                    .hp = if (g.hp > 0) g.hp else layers[g.layer].hp,
                };
                index += 1;
                if (!layer.is_boss) emission += 1;
                last = @max(last, t);
            }
        }
        @import("../core/stable_sort.zig").sort(model.Spawn, entries, {}, earlier);
        return .{ .entries = entries, .first = tick + 1, .duration = @intFromFloat(last) };
    }
};

pub const LayerInfo = specs.LayerInfo;
pub const scale = @import("../catalog/rounds.zig").scale;
