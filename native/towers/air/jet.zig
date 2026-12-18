//! The workshop is stationary. Its air unit can jump to a point or pursue
//! within the workshop's range. Firing range is measured from the air unit.
const std = @import("std");
const specs = @import("../../catalog/types/aircraft.zig");
const air = @import("air.zig");
const model = @import("../../catalog/model.zig");
const World = @import("../../sim/world.zig").World;
pub const Duplicate = specs.Jet.Duplicate;
pub const Config = specs.Jet.Config;
pub const Setup = specs.Jet.Setup;
pub const Jump = specs.Jet.Jump;

// RosaliaMovement.UpdateJump (10b75f0) uses Simulation.time rather
// than roundTime. Travel continues while waiting for the next wave.
fn advanceJump(j: *Jump, s: *air.State, q: Config, max: f32) bool {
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

pub fn jump(s: *air.State, cfg: air.Setup) void {
    if (s.jump) |*j| {
        s.parked = advanceJump(j, s, cfg.jet.?.config, cfg.speed);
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
    scan.global = setup.boost;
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
    goal = .{ .x = @trunc(goal.x * 100) / 100, .y = @trunc(goal.y * 100) / 100 };
    // ApplyMovement (10b3000) and GetCappedVelocity (10b4520).
    const diff = goal.sub(s.pos);
    const distance = @sqrt(diff.len2());
    var cap = cfg.speed;
    if (target == null and distance < q.idle) {
        s.velocity = s.velocity.scaled(q.decay);
    } else if (distance > 0) {
        const force = (1 - @sqrt(s.velocity.len2()) / q.end) * q.force;
        const dir = @import("../../core/track.zig").Vec{ .x = diff.x / distance, .y = diff.y / distance };
        s.velocity = s.velocity.add(dir.scaled(force).scaled(@as(f32, 1) / 60));
        if (distance < q.slow) cap *= q.minimum + distance / q.slow * (1 - q.minimum);
    }
    const speed = @sqrt(s.velocity.len2());
    if (speed > cap) s.velocity = s.velocity.scaled(cap / speed);
    s.pos = s.pos.add(s.velocity.scaled((@as(f32, 1) / 60)));
    s.pos.x = std.math.clamp(s.pos.x, -150, 150);
    s.pos.y = std.math.clamp(s.pos.y, -116, 116);
}

// RosaliaMoverAttack has no weapon, but its RandomPosition.Initialise
// (1107f60) still shuffles all 409 candidate offsets (1c95b40) once.
// PCAT 117 only retains deployment layouts for armed attacks.
pub fn initializeMover(rng: *@import("../../core/random.zig").Stream) void {
    for (0..409) |_| _ = rng.next();
}

pub const Workshop = specs.Jet.Workshop;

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

test "Rosalia mover initializes the shuffle once before any weapons fire" {
    var rng = @import("../../core/random.zig").Stream.init(424242);
    initializeMover(&rng);
    try std.testing.expectEqual(409, rng.draws);
    try std.testing.expectEqual(33702275, rng.next());
}
