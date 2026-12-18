const track = @import("../../core/track.zig");
const std = @import("std");

// The original cell order remains a prefix of the wide grid. This
// keeps deterministic scores and interior tie-breaking stable.
pub const Layout = enum {
    wide,
    compact,
    legacy,

    const columns = [_]f32{ -132, -108, -84, -60, -36, -12, 0, 12, 36, 60, 84, 108, 132 };
    const rows = [_]f32{ -96, -72, -48, -24, 0, 24, 48, 72, 96 };
    const interior = 15 * 11;
    const sample = columns.len * rows.len;
    pub const full = interior + sample - 9 * 5;

    pub fn central(i: usize) track.Vec {
        return .{ .x = @as(f32, @floatFromInt(i / 11)) * 12 - 84, .y = @as(f32, @floatFromInt(i % 11)) * 12 - 60 };
    }

    pub fn points(layout: Layout, a: std.mem.Allocator) ![]const track.Vec {
        const output = try a.alloc(track.Vec, switch (layout) {
            .legacy => interior,
            .compact => sample,
            .wide => full,
        });
        var n: usize = 0;
        if (layout != .compact) {
            for (0..interior) |i| output[i] = central(i);
            n = interior;
        }
        if (layout != .legacy) for (columns) |x| {
            for (rows) |y| {
                if (layout == .wide and @abs(x) <= 84 and @abs(y) <= 60) continue;
                output[n] = .{ .x = x, .y = y };
                n += 1;
            }
        };
        std.debug.assert(n == output.len);
        return output;
    }

    pub fn hasInterior(points_in: []const Point) bool {
        if (points_in.len != full) return false;
        for (points_in[0..interior], 0..) |q, i| {
            const p = central(i);
            if (q.pos.x != p.x or q.pos.y != p.y) return false;
        }
        return true;
    }
};

pub const Point = struct {
    pos: track.Vec,
    valid: bool,
    coverage: f32,

    pub fn sort(points: []Point) void {
        const first: usize = if (Layout.hasInterior(points)) Layout.interior else 0;
        @import("../../core/stable_sort.zig").sort(Point, points[first..], {}, less);
    }

    pub fn less(_: void, a: Point, b: Point) bool {
        return a.pos.x < b.pos.x or (a.pos.x == b.pos.x and a.pos.y < b.pos.y);
    }
};
