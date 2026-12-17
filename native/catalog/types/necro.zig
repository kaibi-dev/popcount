const Vec = @import("../../core/track.zig").Vec;

pub const Lane = struct {
    path: u32,
    middle: f32,
    limit: f32 = 0,
};

pub const Grave = struct {
    owner: i64,
    pos: Vec,
    reach: f32,
    prince: bool,
    capacity: u32,
    decay: u32,
    rate_cap: u32,
    rate_unit: u32,
    damage_cap: u32,
    damage_unit: u32,
    buckets: [4]u32,
    paths: []const Lane,
    selected: ?Lane = null,
    lane: u32,

    pub fn valid(g: Grave, paths: usize) bool {
        if (g.decay >= g.buckets.len or g.rate_cap > 5 or g.damage_cap > 10 or
            g.capacity > 1_000_000 or g.rate_unit == 0 or g.damage_unit == 0) return false;
        for (g.buckets) |n| if (n > g.capacity) return false;
        for (g.paths) |p| if (p.path >= paths) return false;
        if (g.selected) |p| if (p.path >= paths) return false;
        return g.paths.len == 0 or g.lane < g.paths.len;
    }

    pub fn total(g: *const Grave) u32 {
        return @reduce(.Add, @as(@Vector(4, u32), g.buckets));
    }

    pub fn attack(g: *const Grave, levels: []const u32, base: u32) u32 {
        if (levels.len == 0) return base;
        return levels[@min(levels.len - 1, g.total() / g.damage_unit)];
    }

    pub fn deduct(g: *Grave, cost: u32) void {
        var left = cost;
        for (&g.buckets) |*stored| {
            const spend = @min(stored.*, left);
            stored.* -= spend;
            left -= spend;
            if (left == 0) break;
        }
    }

    pub fn eligible(g: *const Grave, pos: Vec) bool {
        return g.total() < g.capacity and g.pos.sub(pos).len2() <= g.reach * g.reach;
    }
};

pub const Wave = struct {
    prince: bool,
    scatter: u32,
    radius: f32,
    minimum: u32,
    maximum: u32 = 1,
    limit: u32 = 1,
    extra: u32 = 1,
    capacity: u32 = 0,
    decay: u32 = 0,
    rate_unit: u32 = 1,
    rate_cap: u32 = 0,
    damage_unit: u32 = 1,
    damage_cap: u32 = 0,

    pub fn valid(q: Wave) bool {
        return q.decay < 4 and q.rate_unit > 0 and q.rate_cap <= 5 and q.damage_cap <= 10 and
            q.damage_unit > 0 and q.capacity <= 1000000 and q.minimum > 0 and (q.prince or q.maximum >= q.minimum) and q.maximum <= 128 and
            q.extra > 0 and q.limit > 0 and q.limit <= 1_000_000 and q.scatter < 1_000_000;
    }
};
