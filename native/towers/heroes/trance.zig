//! TranceBloon.Collide (0101A920) and MermonkeyTrance.Process (012FDBB0).
const std = @import("std");
const model = @import("../../catalog/model.zig");
const Vec = @import("../../core/track.zig").Vec;
const World = @import("../../sim/world.zig").World;
const Bloon = @import("../../bloons/bloon.zig").Bloon;
const Shot = @import("../../combat/projectile.zig").Shot;
const status = @import("../../bloons/status.zig");
const damage = @import("../../combat/damage.zig");
const up: Vec = .{ .y = 1 };

pub const Rule = struct {
    speed: f32,
    moab: f32,
    duration: u32,
    cooldown: u32,
    radius: f32,
    cap: u32,
    immune: u32,
};

fn source(world: *const World, owner: i64) ?*const model.Weapon {
    for (world.data.weapons[0..world.data.firing]) |*w| {
        if (w.owner == owner and world.attack(w.attack).trance != null) return w;
    }
    return null;
}

pub fn reposition(world: *const World, shot: *Shot) void {
    if (source(world, world.data.weapons[shot.weapon].owner)) |w| {
        shot.pos = w.pos;
        shot.height = w.height;
    }
}

pub const Orbit = struct {
    owner: i64,
    rule: Rule,
    origin: Vec,
    rotation: f32,
    entered: bool = false,
    age: u32 = 0,
    ended: ?u32 = null,

    fn approach(self: Orbit, b: *Bloon, to: Vec, rotate: bool) bool {
        const v = to.sub(b.pos);
        const sq = v.len2();
        const step = self.rule.speed;
        if (sq <= step * step) return false;
        const mag = @sqrt(sq);
        const dir = Vec{ .x = v.x / mag, .y = v.y / mag };
        b.pos = b.pos.add(dir.scaled(step));
        if (rotate) b.orient(up.angleTo(dir));
        return true;
    }

    // A completed sequence leaves the mutation installed during its
    // cooldown. Its owner can be gone while the target returns to the track.
    pub fn move(self: *Orbit, b: *Bloon, world: *World, layer: model.Layer) bool {
        self.age += 1;
        if (self.ended) |last| {
            if (self.age - last > self.rule.cooldown) b.trance = null;
            return false;
        }
        const rotate = layer.circles.len != 0;
        if (self.age < self.rule.duration) {
            if (source(world, self.owner)) |w| {
                const to = w.pos.add(Vec.forward(self.rotation).scaled(self.rule.radius));
                if (!self.entered and self.approach(b, to, rotate)) return true;
                self.entered = true;
                b.pos = to;
                b.altitude = w.height + 45;
                if (rotate) b.orient(self.rotation + 90);
                self.rotation += if (layer.moab) self.rule.moab else self.rule.speed;
                return true;
            }
        }
        if (!self.approach(b, self.origin, rotate)) {
            self.ended = self.age;
            b.pos = self.origin;
            b.altitude = null;
        }
        return true;
    }
};

fn detonate(world: *World, shot: *Shot, index: usize, cap: u32) !void {
    const initial = world.bloons.items[index].effects;
    for (initial) |e| {
        const effect = &world.data.effects[e.spec];
        if (effect.dot == model.none or effect.interval == 0) continue;
        const b = &world.bloons.items[index];
        if (b.hp == 0) break;
        // TimedMutator.removeAt counts down. Remainder from the last
        // interval is folded back into the remaining lifetime before div.
        const elapsed = b.elapsed -| e.start;
        const ticks = ((e.expires -| b.elapsed) +| elapsed % effect.interval) / effect.interval;
        const dot = world.attack(effect.dot);
        const raw = @as(f32, @floatFromInt(dot.damageAgainst(b, world))) * @as(f32, @floatFromInt(ticks));
        const amount: u32 = @intFromFloat(model.roundEven(@min(@as(f32, @floatFromInt(cap)), raw)));
        try status.clear(world, b, &.{ effect.name, "Glue" });
        if (amount != 0) try damage.degrade(world, shot, index, shot.attack, shot.weapon, amount + b.bonus, &.{});
    }
}

pub fn collide(world: *World, shot: *Shot, index: usize, rule: Rule) !void {
    const b = &world.bloons.items[index];
    const layer = world.data.layers[b.layer];
    if (layer.properties & rule.immune != 0) return;
    if (b.trance == null and !layer.unliftable) {
        const owner = world.data.weapons[shot.weapon].owner;
        if (source(world, owner)) |w| {
            b.trance = .{ .owner = owner, .rule = rule, .origin = b.pos, .rotation = up.angleTo(b.pos.sub(w.pos)) };
        }
    }
    if (b.effects.len > 0) try detonate(world, shot, index, rule.cap);
}
