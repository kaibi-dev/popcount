//! EatBloon.Collide counts full effective health for capacity. Cash is
//! separate and counts only eligible layers at the current income rate.
const model = @import("../catalog/model.zig");
const World = @import("../sim/world.zig").World;
const Shot = @import("../combat/projectile.zig").Shot;

pub const Collection = struct {
    delay: u32,
    duration: u32,
    collect: f32,
    salvage: f32,
};

const Scatter = struct { count: u32, angle: f32, speed: f32, distance: f32 };

pub const Full = struct { name: []const u8, pierce: f32 };

pub const Rules = struct {
    full: ?Full = null,
    scatter: ?Scatter = null,
    capacity: f32,
    bonus: f32,
    cooldown: u32,
    shared: bool,
    pickup: Collection,

    pub fn limited(self: Rules, world: *World, owner: i64, until: *u32) bool {
        if (self.scatter != null) return false;
        for (world.shots.items) |p| {
            const active = world.attack(p.attack).trap orelse continue;
            if (active.scatter != null or active.shared != self.shared) continue;
            if (!self.shared and world.data.weapons[p.weapon].owner != owner) continue;
            until.* = world.tick +| self.cooldown;
            return true;
        }
        for (world.economy.pickups.items) |p| {
            if (p.trap != null and p.owner == owner) {
                until.* = world.tick +| self.cooldown;
                return true;
            }
        }
        return world.tick < until.*;
    }

    // LimitProjectile with limitByDestroyedPriorProjectile set expires
    // the previous wall when a new wall is actually emitted.
    pub fn replace(world: *World, owner: i64) !void {
        for (world.shots.items) |*p| {
            if (p.pierce == 0 or world.data.weapons[p.weapon].owner != owner) continue;
            const prior = world.attack(p.attack).trap orelse continue;
            if (prior.scatter != null) try prior.emit(world, p);
        }
    }

    // WallOfTrees.FilterCollision (101d690) allows an ordinary bloon
    // to fill the last slot even if its descendants exceed capacity.
    pub fn allows(self: Rules, shot: *const Shot, layer: model.Layer) bool {
        if (self.scatter == null or !layer.moab) return true;
        const value: f32 = @floatFromInt(layer.below + layer.hp);
        return shot.motion.trap_load + value <= self.capacity;
    }

    pub fn eat(self: Rules, world: *World, shot: *Shot, target: usize) !void {
        const b = world.bloons.items[target];
        const layer = world.data.layers[b.layer];
        shot.motion.trap_load += @floatFromInt(layer.below + layer.hp);
        try @import("../combat/damage.zig").degrade(world, shot, target, shot.attack, shot.weapon, 1_000_000_000, &.{});
        if (shot.motion.trap_load < self.capacity) return;
        try self.emit(world, shot);
    }

    fn emit(self: Rules, world: *World, shot: *Shot) !void {
        shot.pierce = 0;
        // WallOfTrees.EmitCash (101d160) checks total eligible layers
        // before dividing the bonus equally over RandomEmission.
        if (self.scatter != null and shot.motion.trap_cash < 10) return;
        const count = if (self.scatter) |s| s.count else 1;
        if (world.economy.pickups.items.len + count > model.max_entities) return error.TooManyPickups;
        const value = if (world.primordial != null) 0 else shot.motion.trap_cash * self.bonus / @as(f32, @floatFromInt(count));
        for (0..count) |_| {
            var end = shot.pos;
            var duration: f32 = 0;
            if (self.scatter) |s| {
                // RandomEmission also samples the two initial offsets
                // when the start radius is zero.
                _ = world.rng.next();
                _ = world.rng.next();
                const dir = @import("../core/track.zig").Vec.forward(world.rng.single() * s.angle);
                end = end.add(dir.scaled(s.distance));
                duration = s.distance / s.speed;
            }
            try world.economy.pickups.append(world.alloc, .{
                .owner = world.data.weapons[shot.weapon].owner,
                .farm = model.none,
                .trap = self.pickup,
                .projectile = if (self.full) |full| .{ .id = world.next_shot, .model = full } else null,
                .value = value,
                .start = shot.pos,
                .end = end,
                .start_z = shot.height,
                .end_z = shot.height,
                .duration = duration,
                .pos = shot.pos,
            });
            world.next_shot += 1;
        }
    }
};

// CollectCreatedProjectile.Initialise (10371f0) expires the old Full
// pickup before converting an open Collidable into a new cash pickup.
pub fn upgrade(m: *@import("../sim/match.zig").Match, t: *@import("../sim/match.zig").Tower) !void {
    if (m.world == null) return;
    try m.ensureBound();
    const w = &m.world.?;
    var n: usize = 0;
    for (w.economy.pickups.items) |p| {
        if (p.trap != null and p.owner == t.id) {
            const amount = p.value * p.trap.?.salvage * w.data.economy.multiplier;
            t.earned += amount;
            m.receive(amount);
            continue;
        }
        w.economy.pickups.items[n] = p;
        n += 1;
    }
    w.economy.pickups.items.len = n;
    n = 0;
    for (w.shots.items) |*shot| {
        if (w.data.weapons[shot.weapon].owner == t.id) if (w.attack(shot.attack).trap) |rules| {
            try rules.emit(w, shot);
            continue;
        };
        w.shots.items[n] = shot.*;
        n += 1;
    }
    w.shots.items.len = n;
    m.next_shot = w.next_shot;
}
