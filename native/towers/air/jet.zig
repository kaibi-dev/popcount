//! The workshop is stationary. Its air unit can jump to a point or pursue
//! within the workshop's range. Firing range is measured from the air unit.
const std = @import("std");
const air = @import("air.zig");
const model = @import("../../catalog/model.zig");
const World = @import("../../sim/world.zig").World;
const Vec = @import("../../core/track.zig").Vec;

pub const Duplicate = struct { interval: u32, count: u32, angle: f32 };
pub const Config = struct {
    force: f32,
    end: f32,
    slow: f32,
    minimum: f32,
    idle: f32,
    decay: f32,
    lead: f32,
    up: u32,
    down: u32,
    jump: f32,

    pub fn valid(q: Config) bool {
        return q.force > 0 and q.end > 0 and q.slow > 0 and q.jump > 0 and
            q.minimum >= 0 and q.minimum <= 1 and q.decay >= 0 and q.decay <= 1;
    }
};

pub const Setup = struct {
    config: Config,
    range: f32,
    pursuit: bool = false,
    alternate: bool = false,
    boost: bool = false,
};

pub const Jump = struct {
    point: Vec,
    lift: u32,
    land: ?u32 = null,

    // RosaliaMovement.UpdateJump (10b75f0) uses Simulation.time rather
    // than roundTime. Travel continues while waiting for the next wave.
    fn advance(j: *Jump, s: *air.State, q: Config, max: f32) bool {
        if (j.lift > 0) {
            j.lift -= 1;
            return true;
        }
        if (j.land) |*remaining| {
            remaining.* -|= 1;
            return remaining.* != 0;
        }
        const delta = j.point.sub(s.pos);
        const step = q.jump * max * (@as(f32, 1) / 60);
        if (delta.len2() <= step * step) {
            s.pos = j.point;
            s.velocity = .{};
            j.land = q.down;
            return q.down != 0;
        }
        s.pos = s.pos.add(delta.scaled(step / @sqrt(delta.len2())));
        return true;
    }
};

pub fn jump(s: *air.State, cfg: air.Setup) void {
    if (s.jump) |*j| {
        s.parked = j.advance(s, cfg.jet.?.config, cfg.speed);
        if (!s.parked) s.jump = null;
    }
}

pub fn advance(s: *air.State, world: *World, cfg: air.Setup, w: model.Weapon) void {
    jump(s, cfg);
    const setup = cfg.jet.?;
    if (s.parked or !setup.pursuit) return;
    const q = setup.config;
    var scan = world.attack(w.attack).*;
    scan.reach = setup.range;
    scan.through = true;
    const target = @import("../../bloons/bloon.zig").select(world, w, &scan, null, null);
    var goal = w.pos;
    if (target) |aim| {
        const b = &world.bloons.items[world.indexOf(aim.id).?];
        const path = world.data.paths[b.path];
        const d = @min(path.length, b.distance + q.lead + world.data.layers[b.layer].radius * 0.5);
        const cache = world.caches[b.path];
        const point = if (world.cached) cache.sample(d) else path.point(cache, d);
        goal = if (@abs(point.x) <= 150 and @abs(point.y) <= 116) point else b.pos;
    }
    // ApplyMovement (10b3000) and GetCappedVelocity (10b4520).
    const diff = goal.sub(s.pos);
    const distance = @sqrt(diff.len2());
    var cap = cfg.speed;
    if (target == null and distance < q.idle) {
        s.velocity = s.velocity.scaled(q.decay);
    } else if (distance > 0) {
        const force = (1 - @sqrt(s.velocity.len2()) / q.end) * q.force;
        s.velocity = s.velocity.add(diff.scaled(force * (@as(f32, 1) / 60) / distance));
        if (distance < q.slow) cap *= q.minimum + distance / q.slow * (1 - q.minimum);
    }
    const speed = @sqrt(s.velocity.len2());
    if (speed > cap) s.velocity = s.velocity.scaled(cap / speed);
    s.pos = s.pos.add(s.velocity.scaled((@as(f32, 1) / 60)));
    s.pos.x = std.math.clamp(s.pos.x, -150, 150);
    s.pos.y = std.math.clamp(s.pos.y, -116, 116);
}

// BuffTowerSellValueInRadius.Calculate (102ef70) sums purchase worth,
// regardless of the resale percentage applied when an ally is sold.
pub const Workshop = struct {
    bases: u64,
    rules: []const Rule,
    pierce: f32,
    discount: f32,
    speed: f32,
    stacks: ?struct { threshold: f32, cap: u32, rate: f32, speed: f32, discount: f32 } = null,

    pub const Rule = struct {
        bases: u64,
        tiers: ?[3][2]u32 = null,
        highest: ?[2]u32 = null,
    };

    pub fn applies(q: Workshop, shop: u32, tiers: [3]u32) bool {
        const bit = @as(u64, 1) << @intCast(shop);
        if (bit & q.bases == 0) return false;
        for (q.rules) |r| {
            if (r.bases & bit == 0) continue;
            if (r.highest) |limit| {
                const highest = @max(tiers[0], tiers[1], tiers[2]);
                if (highest < limit[0] or highest > limit[1]) return false;
            }
            if (r.tiers) |bounds| for (tiers, bounds) |i, limit| {
                if (i < limit[0] or i > limit[1]) return false;
            };
        }
        return true;
    }

    pub fn refresh(q: Workshop, m: *@import("../../sim/match.zig").Match, source: *@import("../../sim/match.zig").Tower) void {
        var worth: f32 = 0;
        for (m.towers.items) |*t| {
            if (t == source or !q.applies(t.shop, t.tiers)) continue;
            if (t.pos.sub(source.pos).len2() > source.range * source.range) continue;
            worth += t.worth;
            t.workshop.pierce = @max(t.workshop.pierce, q.pierce);
            t.workshop.movement = @max(t.workshop.movement, 1 + q.speed);
        }
        if (q.stacks) |s| {
            const n = @min(@as(f32, @floatFromInt(s.cap)), @trunc(worth / s.threshold));
            source.workshop.movement = 1 + n * s.speed;
            source.workshop.rate = 1 + n * s.rate;
            source.workshop.t5 = n * s.discount;
        }
    }
};

pub const Bonuses = struct {
    pierce: f32 = 0,
    rate: f32 = 1,
    movement: f32 = 1,
    t5: f32 = 0,
};

// MoveSpeedSupport.MutatorTower (107a1d0) updates the movement model's
// rates and forces. Rosalia's own mutators also change jumpSpeedScale.
pub fn scale(s: *air.Setup, factor: f32) void {
    if (factor == 1) return;
    if (s.jet) |*j| {
        s.speed *= factor;
        s.turn *= factor;
        j.config.force *= factor;
        j.config.end *= factor;
        j.config.minimum *= factor;
        j.config.jump *= factor;
    } else if (s.heli) |*h| {
        s.speed *= factor;
        h.force *= factor;
        h.end_force *= factor;
        h.repel_force *= factor;
    } else if (s.hover) |*h| {
        s.speed *= factor;
        s.turn *= factor;
        h.minimum *= factor;
        h.min_turn *= factor;
        h.accel *= factor;
        h.brake *= factor;
    } else if (s.plane != null) {
        s.speed *= factor;
        s.turn *= factor;
    }
}
