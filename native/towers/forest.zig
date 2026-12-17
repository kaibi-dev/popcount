//! SpiritOfTheForest.Process grows concentric DamageOverTimeZones. Continue
//! the shared random stream for each vine added to a newly reached annulus.
const std = @import("std");
const Match = @import("../sim/match.zig").Match;
const Vec = @import("../core/track.zig").Vec;
pub const Area = struct { radius: f32, on_screen: bool, effect: u32 };
const World = @import("../sim/world.zig").World;
const status = @import("../bloons/status.zig");
const model = @import("../catalog/model.zig");
const Emission = @import("../combat/projectile.zig").Emission;

pub const Rupture = struct { attack: u32, interval: u32 };
const Explosion = struct { spec: Rupture, current: usize, end: usize, wait: u32 = 0 };

pub const Setup = struct {
    slot: u32,
    limit: f32,
    growth: f32,
    step: f32,
    rings: []const []const Vec,
    areas: []const Area,
    initial: State,

    pub fn validate(self: Setup, data: *const model.Inputs) !void {
        if (self.slot >= data.firing or self.step <= 0 or self.limit <= 0 or self.growth < 0 or
            self.initial.ring > self.rings.len) return error.InvalidForest;
        for (self.areas) |area| if (area.effect >= data.effects.len) return error.InvalidForest;
    }
};

pub const State = struct {
    radius: f32,
    generated: f32,
    ring: usize,
    explosion: ?Explosion = null,
    paused: u32 = 0,

    pub fn update(self: *State, world: *World, setup: *const Setup) !void {
        if (world.tick < world.data.weapons[setup.slot].not_before) return;
        // Zoned samples the previous generated radius. SpiritOfTheForest
        // grows the next annulus in its own Process pass (10c6910).
        const active_radius = self.generated;
        if (self.explosion != null) {
            self.paused += 1;
            try self.explode(world, setup);
        } else {
            // Process uses the difference from the last growing round tick.
            const elapsed: f32 = @floatFromInt(self.paused + 1);
            self.paused = 0;
            self.radius = @min(setup.limit, self.radius + setup.growth * elapsed);
        }
        while (setup.step < self.radius - self.generated) {
            if (self.ring >= setup.rings.len) return error.InvalidForest;
            for (setup.rings[self.ring]) |_| {
                _ = world.rng.next();
                _ = world.rng.next();
                _ = world.rng.next();
            }
            self.ring += 1;
            self.generated += setup.step;
        }
        const center = world.data.weapons[setup.slot].pos;
        for (0..world.bloons.items.len) |index| {
            const pos = world.bloons.items[index].pos;
            const distance = pos.sub(center).len2();
            for (setup.areas) |area| {
                // An exit can deal damage and append children. Reacquire
                // the host before checking the next zone.
                const b = &world.bloons.items[index];
                if (b.hp == 0) break;
                const r = @min(active_radius, area.radius);
                const name = world.data.effects[area.effect].name;
                // Zoned.IsInZone (29aaf70) checks the transform and
                // DamageOverTimeZone.FilterBloon (10462c0). Neither
                // clips a grown vine to the visible rectangle.
                const inside = distance <= r * r;
                const present = status.has(b, world, name);
                if (inside and !present) try status.attach(world, b, area.effect, setup.slot, 0);
                if (!inside and present) {
                    // DamageOverTimeZone.BloonExit (1046290) removes the
                    // mutator. OnDestroy (1324270) checks the due tick.
                    const outgoing = b.*;
                    try status.clear(world, b, &.{name});
                    try status.finishRemoved(world, index, &outgoing);
                }
            }
        }
    }

    // VineRupture.Process (11a3550) advances one annulus per interval,
    // including gaps. It resets growth when the last vine has exploded.
    pub fn explode(self: *State, world: *World, setup: *const Setup) !void {
        const run = if (self.explosion) |*v| v else return;
        if (run.wait > 1) {
            run.wait -= 1;
            return;
        }
        for (setup.rings[run.current]) |pos| {
            const burst = Emission{ .weapon = setup.slot, .attack = run.spec.attack, .pos = pos };
            try burst.release(world);
        }
        try world.flush();
        run.current += 1;
        if (run.current == run.end) {
            self.* = .{ .radius = 0, .generated = 0, .ring = 0, .paused = self.paused };
        } else run.wait = run.spec.interval;
    }
};

pub const Plant = struct {
    rings: []const []const Vec,
    state: State,

    pub fn clone(p: *Plant, a: std.mem.Allocator) !void {
        const rings = try a.alloc([]const Vec, p.rings.len);
        for (rings, p.rings) |*dst, src| dst.* = try a.dupe(Vec, src);
        p.rings = rings;
    }

    pub fn ready(p: *const Plant) bool {
        if (p.state.explosion != null) return false;
        for (p.rings[0..p.state.ring]) |ring| if (ring.len != 0) return true;
        return false;
    }

    pub fn activate(p: *Plant, spec: Rupture) void {
        var first: usize = 0;
        var end = p.state.ring;
        while (first < end and p.rings[first].len == 0) first += 1;
        while (first < end and p.rings[end - 1].len == 0) end -= 1;
        if (first != end) p.state.explosion = .{ .current = first, .end = end, .spec = spec };
    }
};

pub const Config = struct {
    limit: f32,
    growth: f32,
    step: f32,
    offset: f32,
    areas: []const Area,

    pub fn validate(c: Config, effects: usize, weapons: usize) !void {
        if ((c.areas.len != 3 and c.areas.len != 1) or weapons == 0 or c.limit <= 0 or c.growth < 0 or c.step <= 0 or c.limit / c.step > 65535) return error.InvalidForest;
        for (c.areas) |area| if (area.effect >= effects) return error.InvalidForest;
    }

    // SpiritOfTheForest.GeneratePositions (10c5270) visits alternate
    // segments. Placement consumes two offset draws regardless of clipping.
    // Retain path order within each annulus for VineRupture.ExplodeAtVine.
    pub fn plant(c: Config, m: *Match, center: Vec, reach: f32) !Plant {
        const count: usize = @intFromFloat(c.limit / c.step);
        const a = m.storage.allocator();
        const buckets = try a.alloc(std.ArrayList(Vec), count + 1);
        @memset(buckets, .empty);
        for (m.data().setup.paths, m.catalog.caches) |path, cache| {
            var start: f32 = 0;
            while (start < path.length) : (start += 14) {
                const middle = (start + @min(start + 7, path.length)) * 0.5;
                if (path.effects.len != 0 and path.effect(middle).immune) continue;
                var p = if (cache.count != 0) cache.sample(middle) else path.point(cache, middle);
                p.x += m.rng.single() * c.offset - c.offset * 0.5;
                p.y += m.rng.single() * c.offset - c.offset * 0.5;
                if (@abs(p.x) > 150 or @abs(p.y) > 116) continue;
                const distance = p.sub(center).len2();
                for (buckets, 0..) |*bucket, i| {
                    const lo = @as(f32, @floatFromInt(i)) * c.step;
                    const hi = @as(f32, @floatFromInt(i + 1)) * c.step;
                    if (lo * lo < distance and distance < hi * hi) {
                        try bucket.append(a, p);
                        break;
                    }
                }
            }
        }
        const rings = try a.alloc([]const Vec, buckets.len);
        for (rings, buckets) |*ring, bucket| ring.* = bucket.items;
        return .{ .rings = rings, .state = .{ .radius = reach, .generated = 0, .ring = 0 } };
    }
};
