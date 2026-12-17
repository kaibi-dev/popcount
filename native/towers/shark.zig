//! A bite either pulls its victim home or latches to the surviving layer.
//! GreatWhiteEffect.SetGrabbedBloon 0136AC20, CreateGreatWhiteEffect.Collide 00FC6A30.
const model = @import("../catalog/model.zig");
const Vec = @import("../core/track.zig").Vec;
const World = @import("../sim/world.zig").World;
const Shot = @import("../combat/projectile.zig").Shot;
const Emission = @import("../combat/projectile.zig").Emission;
const Bloon = @import("../bloons/bloon.zig").Bloon;
const seconds: f32 = 1.0 / 60.0;

pub const Rules = @import("../catalog/types/companions.zig").Shark.Rules;
pub const Drag = @import("../catalog/types/companions.zig").Shark.Drag;

fn update(self: *Drag, world: *World, slot: u32) !bool {
    const rules = world.attack(self.bite).get(.shark).?;
    var pos: Vec = undefined;
    if (self.victim != 0) {
        const index = world.indexOf(self.victim);
        if (world.tick >= self.ends or index == null or !self.matches(world.bloons.items[index.?])) {
            world.cycles[slot].limited_until = world.tick + rules.detach;
            return false;
        }
        pos = world.bloons.items[index.?].pos;
    } else {
        if (world.tick >= self.ends) return false;
        const age: f32 = @floatFromInt(world.tick - self.started);
        const span: f32 = @floatFromInt(self.ends - self.started);
        pos = self.origin.add(self.destination.sub(self.origin).scaled(age / span));
    }
    if (world.tick >= self.next) {
        const request = Emission{ .weapon = slot, .attack = rules.thrash, .pos = pos };
        try request.release(world);
        self.next = world.tick + if (self.victim == 0) rules.interval else rules.rate;
    }
    return true;
}

pub fn advance(world: *World) !void {
    world.dragging = false;
    for (world.cycles[0..world.data.firing], 0..) |*c, i| {
        if (c.drag) |*d| {
            if (world.data.weapons[i].muted_until == model.none or !try update(d, world, @intCast(i))) {
                c.drag = null;
            } else world.dragging = true;
        }
    }
}

pub fn blocksRound(world: *const World) bool {
    for (world.cycles[0..world.data.firing]) |*c| {
        if (c.drag) |d| if (d.victim == 0) return true;
    }
    return false;
}

pub fn speed(world: *const World, b: *const Bloon) f32 {
    for (world.cycles[0..world.data.firing]) |*c| {
        if (c.drag) |d| if (d.matches(b.*)) return world.attack(d.bite).get(.shark).?.speed;
    }
    return 1;
}

pub fn traveling(world: *const World, owner: i64) bool {
    for (world.shots.items) |*s| {
        if (world.data.weapons[s.weapon].owner == owner and world.attack(s.attack).value(.shark_launcher)) return true;
    }
    return false;
}

// After a checkpoint, a traveling projectile may have its own retired credit
// slot. Recover the live launcher by handler, never by the incoming slot.
pub fn collide(world: *World, shot: *Shot, target: usize, rules: Rules) bool {
    const owner = world.data.weapons[shot.weapon].owner;
    for (world.data.weapons[0..world.data.firing], 0..) |w, i| {
        if (w.owner != owner or !world.attack(w.attack).value(.shark_launcher) or w.muted_until == model.none) continue;
        const c = &world.cycles[i];
        if (c.drag != null or c.limited_until > world.tick) return false;
        const b = world.bloons.items[target];
        const layer = world.data.layers[b.layer];
        const pull = rules.pulls(layer);
        var duration = rules.latch_age;
        if (pull) {
            const t = rules.duration(layer, b.hp);
            duration = @as(u32, @intFromFloat(t * 60)) - 4;
            const recovery = t + @as(f32, @floatFromInt(rules.post)) * seconds;
            c.limited_until = world.tick + @as(u32, @intFromFloat(recovery / seconds));
        } else {
            // The attached projectile has an identity even though its state
            // lives in the weapon cycle rather than the collision grid.
            world.next_shot += 1;
        }
        c.drag = .{
            .wave = b.wave,
            .bite = shot.attack,
            .victim = if (pull) 0 else b.id,
            .layer = b.layer,
            .origin = b.pos,
            .destination = w.pos,
            .started = world.tick,
            .ends = world.tick + duration,
            .next = world.tick + if (pull) rules.interval else rules.rate,
        };
        c.initialized = true;
        world.dragging = true;
        return pull;
    }
    return false;
}
