const schedule = @import("schedule.zig");
const Group = schedule.Group;
const model = @import("../model.zig");
const std = @import("std");

pub const Entry = struct {
    group: Group,
    score: f32,
    bounds: []const [2]u32,

    pub fn eligible(self: *const Entry, n: u32) bool {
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
};
