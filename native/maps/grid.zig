//! Static placement work shared by all rollouts of one catalog.
const std = @import("std");
const track = @import("../core/track.zig");

pub const Layout = @import("../catalog/types/grid.zig").Layout;
pub const Point = @import("../catalog/types/grid.zig").Point;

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
