//! Static placement work shared by all rollouts of one catalog.
const std = @import("std");
const track = @import("../core/track.zig");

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
    const full = interior + sample - 9 * 5;

    fn central(i: usize) track.Vec {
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

    fn hasInterior(points_in: []const Point) bool {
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
        std.mem.sort(Point, points[first..], {}, less);
    }

    fn less(_: void, a: Point, b: Point) bool {
        return a.pos.x < b.pos.x or (a.pos.x == b.pos.x and a.pos.y < b.pos.y);
    }
};

/// Tactical points are computed before considering any chosen action.
/// Pairing every placement with every other would make a quadratic mask.
pub const Samples = struct {
    pub const max_anchors = 32;
    const max_path = 16;
    const max_grid = Layout.full;
    const max_targets = max_anchors + max_path + 3;
    points: [max_targets + max_grid]track.Vec = undefined,
    total: usize = 0,
    pairs: usize = 0,

    fn add(s: *Samples, p: track.Vec) void {
        if (@abs(p.x) > 220 or @abs(p.y) > 160) return;
        for (s.points[0..s.total]) |q| if (p.x == q.x and p.y == q.y) return;
        std.debug.assert(s.total < s.points.len);
        s.points[s.total] = p;
        s.total += 1;
    }

    pub fn targets(s: *const Samples) []const track.Vec {
        return s.points[0..s.pairs];
    }
    pub fn all(s: *const Samples) []const track.Vec {
        return s.points[0..s.total];
    }

    pub fn prepareSamples(paths: []const track.Path, caches: []const track.Cache, sites: []const []const Point, anchors: []const track.Vec, focus: [2]?track.Vec) Samples {
        var s: Samples = .{};
        for (anchors) |p| s.add(p);
        s.add(.{});
        const n = @min(paths.len, max_path);
        const per = @divFloor(max_path, n);
        for (paths[0..n], caches[0..n]) |path, cache| {
            const start = @max(0, path.spawn);
            const distance = @max(0, path.leak - start);
            for (0..per) |i| {
                const t = (@as(f32, @floatFromInt(i)) + 0.5) / @as(f32, @floatFromInt(per));
                const d = start + t * distance;
                const from = @trunc(d / 7) * 7;
                const mid = (from + @min(path.length, from + 7)) * 0.5;
                s.add(if (cache.count > 0) cache.sample(mid) else path.point(cache, mid));
            }
        }
        for (focus) |target| if (target) |p| s.add(p);
        s.pairs = s.total;
        // Site validity is tower-specific. Anchors for other abilities and
        // equipment must also include sites invalid for this first shop.
        for (sites) |grid| {
            if (grid.len == 0) continue;
            const count = @min(max_grid, grid.len);
            for (0..count) |i| s.add(grid[i * grid.len / count].pos);
            break;
        }
        return s;
    }
};
