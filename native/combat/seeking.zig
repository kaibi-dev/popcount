//! BloonManager.GetClosestTarget (1309fb0) ranks the path snapshot.
//! Targetting.CanHitMoab (1319ff0) also tests live, rotated circles
//! outside the bracket. GetNewTarget (1019de0) retains just the bloon.
const std = @import("std");
const Vec = @import("../core/track.zig").Vec;

pub const Bracket = struct { path: u32, distance: f32 };

pub fn inBlimpQuery(distance2: f32, range: f32) bool {
    const radius = range + 40;
    return distance2 < radius * radius;
}

pub const Search = struct {
    origin: Vec,
    range: f32,
    limit: f32,
    nearest: bool,
    best: f32 = std.math.inf(f32),
    target: ?usize = null,

    pub fn contains(s: Search, distance2: f32, pos: Vec, axis: Vec, circles: []const [3]f32) bool {
        if (distance2 <= s.limit * s.limit) return true;
        for (circles) |circle| {
            const point = pos.add(offset(axis, circle));
            const reach = s.range + circle[2];
            if (point.sub(s.origin).len2() < reach * reach) return true;
        }
        return false;
    }

    pub fn consider(s: *Search, index: usize, distance2: f32, progress: f32) void {
        const rank = if (s.nearest) distance2 else @trunc(progress / 7);
        if (rank < s.best) {
            s.best = rank;
            s.target = index;
        }
    }
};

pub fn offset(axis: Vec, circle: [3]f32) Vec {
    return .{ .x = axis.y * circle[0] + axis.x * circle[1], .y = axis.y * circle[1] - axis.x * circle[0] };
}
