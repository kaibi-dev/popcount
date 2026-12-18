//! Rosalia's activated attacks. Scatter follows its target until it is lost.
//! Kinetic Charge acquires a blimp after deploying, then rides the target.
const std = @import("std");
const World = @import("../sim/world.zig").World;
const projectiles = @import("projectile.zig");
const Shot = projectiles.Shot;
const Vec = @import("../core/track.zig").Vec;
pub const Spec = @import("../catalog/types/projectiles.zig").Missile.Spec;

fn target(w: *const World, slot: u32, id: u32, pos: Vec, camo: bool) ?usize {
    var item = w.data.weapons[slot];
    item.pos = pos;
    item.attack = id;
    var a = w.attack(id).*;
    a.camo = camo or a.camo;
    const aim = @import("../bloons/bloon.zig").select(w, item, &a, null, null) orelse return null;
    return w.indexOf(aim.id);
}

pub fn available(w: *const World, slot: u32, id: u32, camo: bool) bool {
    return w.attack(id).get(.missile).?.charge != null or target(w, slot, id, w.data.weapons[slot].pos, camo) != null;
}

pub fn fire(w: *World, slot: u32, id: u32, camo: bool) !void {
    const a = w.attack(id);
    const q = a.get(.missile).?;
    const owner = w.data.weapons[slot];
    var origin = owner.pos;
    var victim: u32 = 0;
    var state = State{ .started = w.clock, .since = w.tick };
    if (q.area != null) {
        const i = target(w, slot, id, owner.pos, camo) orelse return;
        origin = w.bloons.items[i].pos;
        victim = w.bloons.items[i].id;
    }
    var end = origin;
    if (q.charge != null) {
        // KineticChargeProjectile.SetStartPosition (febf00).
        const min = q.spread / 5;
        const r = (q.spread - min) * w.rng.single() + min;
        end = origin.add(Vec.forward(w.rng.single() * 360).scaled(r));
        state.started = 0;
    }
    try w.addShot(.{
        .id = w.next_shot,
        .attack = id,
        .weapon = slot,
        .pos = origin,
        .target = victim,
        .origin = origin,
        .dir = .{},
        .inherit_camo = camo,
        .height = if (q.charge != null) 251 else owner.height,
        .ttl = a.lifetime,
        .pierce = if (q.charge != null) 9999999 else 1,
        .radius = a.radius,
        .step = 0,
        .motion = .{ .missile = state, .end = end },
    });
    w.next_shot += 1;
    w.fire_count += 1;
}

pub const State = @import("../catalog/types/projectiles.zig").Missile.State;

fn explode(self: *State, w: *World, shot: *Shot, q: Spec, lost: u32) !bool {
    const order = projectiles.Emission{ .weapon = shot.weapon, .attack = q.payload, .pos = shot.pos, .height = shot.height };
    const first = w.created.items.len;
    try order.release(w);
    if (q.charge) |charge| for (w.created.items[first..]) |*p| {
        p.motion.bonus_damage = @min(lost, charge.cap);
    };
    self.health = 0;
    shot.ttl = 0;
    return false;
}

pub fn advance(self: *State, w: *World, shot: *Shot, q: Spec) !bool {
    shot.elapsed += 1;
    shot.ttl -|= 1;
    if (q.area) |area| {
        if (w.indexOf(shot.target)) |i| {
            const b = &w.bloons.items[i];
            shot.pos = b.pos;
            shot.motion.end_z = @import("../bloons/geometry.zig").height(b, w);
        } else shot.height = shot.motion.end_z;
        // CheckEffectsAndProjectile (fce3c0) uses a strict comparison
        // against the initial delay, so the first pulse is one interval later.
        const age = w.clock -| self.started;
        if (age > q.delay and self.emitted < area.count and (age - q.delay) / area.interval > self.emitted) {
            const seed = (self.started +% self.emitted) *% 0x0ccccccc;
            var rng = @import("../core/random.zig").Seeded.init(@bitCast(seed));
            const dir = Vec.forward(rng.single() * 360);
            const v = shot.pos.add(dir.scaled(rng.single() * q.spread));
            const origin = Vec{ .x = @trunc(v.x * 1000) / 1000, .y = @trunc(v.y * 1000) / 1000 };
            const order = projectiles.Emission{ .weapon = shot.weapon, .attack = q.payload, .pos = origin, .height = w.data.terrain.elevation(origin) };
            try order.release(w);
            self.emitted += 1;
        }
        return shot.ttl != 0;
    }

    const charge = q.charge.?;
    const age = w.tick -| self.since;
    if (self.health == 0 and age < q.delay) {
        const t = @as(f32, @floatFromInt(age)) / @as(f32, @floatFromInt(q.delay));
        shot.pos = shot.origin.add(shot.motion.end.sub(shot.origin).scaled(@import("../core/trig.zig").sincos(t * (std.math.pi / 2.0)).sin));
        return true;
    }
    if (shot.target == 0) {
        const i = target(w, shot.weapon, shot.attack, shot.pos, shot.inherit_camo) orelse return shot.ttl != 0;
        shot.target = w.bloons.items[i].id;
        return true;
    }
    const index = w.indexOf(shot.target) orelse return explode(self, w, shot, q, self.health);
    const b = &w.bloons.items[index];
    const layer = w.data.layers[b.layer];
    const health: u32 = @intCast(@min(std.math.maxInt(u32), layer.below +| b.hp));
    const diff = b.pos.sub(shot.pos);
    const radius = layer.radius + shot.radius;
    if (self.health == 0 and diff.len2() > radius * radius) {
        const distance = @sqrt(diff.len2());
        shot.dir = .{ .x = diff.x / distance, .y = diff.y / distance };
        shot.pos = shot.pos.add(shot.dir.scaled(@min(distance, charge.speed / 60)));
        return true;
    }
    shot.pos = b.pos;
    if (self.health == 0) {
        self.health = health;
        self.since = w.tick;
    }
    const lost = self.health -| health;
    if (lost >= charge.threshold or w.tick - self.since >= charge.duration)
        return explode(self, w, shot, q, lost);
    return shot.ttl != 0;
}
