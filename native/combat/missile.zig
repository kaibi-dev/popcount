//! Rosalia's activated attacks. Scatter remains at the initial target.
//! Kinetic Charge acquires a blimp after deploying, then rides the target.
const std = @import("std");
const model = @import("../catalog/model.zig");
const World = @import("../sim/world.zig").World;
const projectiles = @import("projectile.zig");
const Shot = projectiles.Shot;
const Vec = @import("../core/track.zig").Vec;

pub const Spec = struct {
    payload: u32,
    delay: u32,
    spread: f32,
    area: ?struct { interval: u32, count: u32 } = null,
    charge: ?struct { duration: u32, threshold: u32, cap: u32, speed: f32 } = null,

    pub fn valid(q: Spec, attacks: usize) bool {
        if (q.payload >= attacks or q.spread < 0 or (q.charge == null) == (q.area == null)) return false;
        if (q.area) |area| return area.interval > 0 and area.count > 0;
        return q.delay != 0 and q.charge.?.speed > 0;
    }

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
        return w.attack(id).missile.?.charge != null or target(w, slot, id, w.data.weapons[slot].pos, camo) != null;
    }

    pub fn fire(w: *World, slot: u32, id: u32, camo: bool) !void {
        const a = w.attack(id);
        const q = a.missile.?;
        const owner = w.data.weapons[slot];
        var origin = owner.pos;
        var state = State{ .started = w.clock, .since = w.tick };
        if (q.area != null) {
            const i = target(w, slot, id, owner.pos, camo) orelse return;
            origin = w.bloons.items[i].pos;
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
            .origin = origin,
            .dir = .{},
            .inherit_camo = camo,
            .height = owner.height,
            .ttl = a.lifetime,
            .pierce = 1,
            .radius = a.radius,
            .step = 0,
            .motion = .{ .missile = state, .end = end },
        });
        w.next_shot += 1;
        w.fire_count += 1;
    }
};

pub const State = struct {
    started: u32 = 0,
    since: u32 = 0,
    emitted: u32 = 0,
    health: u32 = 0,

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
            // CheckEffectsAndProjectile (fce3c0) uses a strict comparison
            // against the initial delay, so the first pulse is one interval later.
            const age = w.clock -| self.started;
            if (age > q.delay and self.emitted < area.count and (age - q.delay) / area.interval > self.emitted) {
                const seed = (self.started +% self.emitted) *% 0x0ccccccc;
                var rng = @import("../core/random.zig").Seeded.init(@bitCast(seed));
                const dir = Vec.forward(rng.single() * 360);
                const v = shot.pos.add(dir.scaled(rng.single() * q.spread));
                const origin = Vec{ .x = @trunc(v.x * 1000) / 1000, .y = @trunc(v.y * 1000) / 1000 };
                const order = projectiles.Emission{ .weapon = shot.weapon, .attack = q.payload, .pos = origin, .height = shot.height };
                try order.release(w);
                self.emitted += 1;
            }
            return shot.ttl != 0;
        }

        const charge = q.charge.?;
        const age = w.tick -| self.since;
        if (self.health == 0 and age < q.delay) {
            const t = @as(f32, @floatFromInt(age)) / @as(f32, @floatFromInt(q.delay));
            shot.pos = shot.origin.add(shot.motion.end.sub(shot.origin).scaled(@sin(t * std.math.pi / 2.0)));
            return true;
        }
        if (shot.target == 0) {
            const i = Spec.target(w, shot.weapon, shot.attack, shot.pos, shot.inherit_camo) orelse return shot.ttl != 0;
            shot.target = w.bloons.items[i].id;
        }
        const index = w.indexOf(shot.target) orelse return self.explode(w, shot, q, self.health);
        const b = &w.bloons.items[index];
        const layer = w.data.layers[b.layer];
        const health: u32 = @intCast(@min(std.math.maxInt(u32), layer.below +| b.hp));
        const diff = b.pos.sub(shot.pos);
        const radius = layer.radius + shot.radius;
        if (self.health == 0 and diff.len2() > radius * radius) {
            const distance = @sqrt(diff.len2());
            shot.dir = diff.scaled(1 / distance);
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
            return self.explode(w, shot, q, lost);
        return shot.ttl != 0;
    }
};
