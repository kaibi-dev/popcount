//! RandomPosition.CalculatePossibleOffsets (1107380), Shuffle (1c95b40),
//! UpdateValidPositions (1108430) and CheckPositions (11077c0).
const std = @import("std");
const track = @import("../core/track.zig");
const place = @import("../maps/placement.zig");
const Match = @import("../sim/match.zig").Match;
const Vec = track.Vec;
const Point = @import("../bloons/bloon.zig").Point;
const Allocator = std.mem.Allocator;
pub const Layout = @import("../catalog/types/deployments.zig").Deployment.Layout;

pub const Candidate = struct {
    location: Point,
    near: bool,
};

pub const Pattern = struct {
    slot: u32,
    radius: f32,
    options: []const Candidate,

    /// Tower creation or sale changes the blocked group without shuffling.
    pub fn targets(self: Pattern, m: *const Match, alloc: Allocator) ![]const Point {
        const shape = place.Shape{ .radius = self.radius };
        var best: u8 = 4;
        var result: std.ArrayList(Point) = .empty;
        for (self.options) |q| {
            var rank: u8 = if (q.near) 0 else 2;
            if (rank > best) continue;
            for (m.towers.items) |*other| {
                // RandomPosition.CheckPositions (11077c0) asks Map.CanPlace
                // about the active footprint. The transformed spawner keeps
                // the first Temple's exclusion radius around its origin.
                var obstacle = m.data().shop[other.shop].shape;
                if (other.temple.count != 0) obstacle.radius = if (other.temple.count == 1 or other.temple.vengeful) 20 else 25;
                if (shape.overlaps(q.location.pos, obstacle, other.pos)) {
                    rank += 1;
                    break;
                }
            }
            if (rank < best) {
                result.clearRetainingCapacity();
                best = rank;
            }
            if (rank == best) try result.append(alloc, q.location);
        }
        return result.items;
    }

    pub fn create(m: *Match, origin: Vec, slot: u32, cfg: Layout) !Pattern {
        var scratch: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer scratch.deinit();
        const a = scratch.allocator();
        var offsets: std.ArrayList(Vec) = .empty;
        const rings: u32 = @intFromFloat((cfg.end - cfg.start) / cfg.spacing);
        for (0..rings) |ring| {
            const y = cfg.start + @as(f32, @floatFromInt(ring)) * cfg.spacing;
            try offsets.append(a, .{ .y = y });
            const half = if (y > 0) cfg.spacing * 0.5 / y else 2;
            const angle: f32 = if (half <= 1) @as(f32, @floatCast(std.math.asin(@as(f64, half)))) * track.degrees * 2 else 90;
            var i: u32 = 1;
            while (@as(f32, @floatFromInt(i)) * angle < (360 - angle) + 0.01) : (i += 1) {
                if (offsets.items.len >= 65536) return error.TooManyDeploymentSites;
                try offsets.append(a, Vec.forward(@as(f32, @floatFromInt(i)) * angle).scaled(y));
            }
        }
        // The synchronized stream fills the whole swap buffer, even its unused tail.
        const swaps = try a.alloc(u32, @max(200, offsets.items.len));
        for (swaps) |*j| j.* = m.rng.between(0, @intCast(offsets.items.len));
        var remaining = offsets.items.len;
        while (remaining > 1) {
            remaining -= 1;
            std.mem.swap(Vec, &offsets.items[remaining], &offsets.items[swaps[remaining]]);
        }
        const input = &m.data().setup;
        const shape = place.Shape{ .radius = cfg.radius };
        const camera = if (m.catalog.caches[0].count != 0) 10 / track.camera else 0;
        const eye = Vec{ .x = origin.x, .y = origin.y - camera };
        var options: std.ArrayList(Candidate) = .empty;
        for (offsets.items) |offset| {
            const raw = origin.add(offset);
            const pos = Vec{ .x = @trunc(raw.x * 100) / 100, .y = @trunc(raw.y * 100) / 100 };
            var z: f32 = 0;
            if (cfg.surfaces.len > 0) {
                const tile = place.location(input.terrain.areas, cfg.surfaces, 0, shape, &.{}, pos, .{ .ice = @import("support.zig").frozen(m, pos) }) orelse continue;
                z = if (tile.dependent) input.terrain.elevation(pos) else tile.height;
            }
            const near = for (input.centers) |p| {
                if (pos.sub(p).len2() < cfg.ideal * cfg.ideal) break true;
            } else false;
            try options.append(a, .{ .location = .{ .pos = pos, .height = z, .rotation = pos.sub(eye).rotation() }, .near = near });
        }
        return .{ .slot = slot, .radius = cfg.radius, .options = try m.storage.allocator().dupe(Candidate, options.items) };
    }
};

pub fn clone(a: Allocator, patterns: []const Pattern) ![]const Pattern {
    const out = try a.dupe(Pattern, patterns);
    for (out) |*p| p.options = try a.dupe(Candidate, p.options);
    return out;
}

test "deployment equality compares surface values, not allocation identity" {
    var rules = [_]place.Surface{.{ .types = 1, .allowed = 1, .land = true }};
    var copy = rules;
    const layout = Layout{ .start = 1, .end = 15, .spacing = 3, .radius = 1, .ideal = 2, .surfaces = &rules };
    var other = layout;
    other.surfaces = &copy;
    try std.testing.expect(layout.same(other));
    other.spacing += 1;
    try std.testing.expect(!layout.same(other));
    other.spacing = layout.spacing;
    copy[0].allowed = 0;
    try std.testing.expect(!layout.same(other));
}
