//! BossBloonManager, health triggers and encounter dispatch. Ordinary
//! matches leave the encounter table empty. Actor indices remain stable
//! when killed bloons are compacted or when split children grow the list.
const std = @import("std");
const model = @import("../catalog/model.zig");
const spec = @import("spec.zig");
const state = @import("state.zig");
const emit = @import("emission.zig");
const storm = @import("storm.zig");
const serpent = @import("serpent.zig");
const portal = @import("portal.zig");
const lych = @import("lych.zig");
const heat = @import("heat.zig");
const World = @import("../sim/world.zig").World;
const Bloon = @import("../bloons/bloon.zig").Bloon;
const none = model.none;

pub fn enter(w: *World, b: *Bloon) !void {
    const index = w.data.layers[b.layer].encounter;
    if (index == none) {
        if (w.boss.actors.items.len != 0) {
            try storm.entry(w, b);
            portal.redirect(w, b);
        }
        return;
    }
    const cfg = &w.data.encounters[index];
    if (w.boss.actors.items.len >= model.max_entities) return error.TooManyBossActors;
    b.encounter = @intCast(w.boss.actors.items.len);
    const s = try w.boss.actors.addOne(w.alloc);
    s.* = .{ .id = b.id, .rule = index, .maximum = b.hp, .lowest = b.hp, .started = w.clock };
    if (cfg.family().main()) {
        // BossSpawnedEvent (fe23e0) destroys directly, bypassing on-expire
        // emissions. Include instances awaiting publication this frame.
        for ([_]@TypeOf(&w.shots){ &w.shots, &w.created }) |list| {
            var kept: usize = 0;
            for (list.items) |*shot| {
                if (w.attack(shot.attack).value(.expire_on_boss_spawn)) continue;
                if (&list.items[kept] != shot) list.items[kept] = shot.*;
                kept += 1;
            }
            list.items.len = kept;
        }
        try w.process_list.syncShots(w.shots.items);
        // Spawner.Emit (12b2220) retains the radius-adjusted entrance
        // for a zero startingDist, as used by the headless boss calendar.
        if (b.wave != none) {
            const lane = w.data.paths[b.path];
            emit.position(w, b, lane.spawn + lane.boss_spawn);
        }
        // SpawnDeathAnim.OnSpawn (1362f30) releases after the movement
        // turn on elapsed + length + 1 (Process, 1363040).
        if (cfg.intro != 0) {
            b.landing = w.clock +| cfg.intro +| 2;
            b.invulnerable = true;
        }
    }
    switch (cfg.behavior) {
        .Bloonarius, .DreadRockBloon, .DiamondBloon, .DiamondbackHead, .DiamondbackMiddle, .DiamondbackTail => {},
        .Dreadbloon => |q| try shell(w, b, s, q, q.on_spawn),
        .Vortex => |q| s.next = w.clock +| q.pulse,
        .Phayze => |q| portal.begin(w, b, s, q),
        .Blastapopoulos => |q| heat.begin(w, s, q),
        .Lych => |q| lych.begin(w, s, q),
        .MiniLych => |interval| s.next = w.clock +| interval,
        .Tombstone => |q| s.next = w.clock +| q.initial,
        .Diamondback => |q| try serpent.begin(w, b, s, q),
    }
}

fn shell(w: *World, b: *Bloon, s: *state.Actor, q: spec.Shell, spawn: bool) !void {
    // GenerateArmourAction.OnSpawn (1368fb0), ApplyTowerSetImmunity
    // (1364690, 13646d0). Immunity persists when the shell breaks.
    s.armour = q.amount;
    s.speed = q.speed;
    s.immunity = q.immunities[s.skulls];
    b.removed |= w.data.layers[b.layer].properties & ~q.properties;
    if (spawn) {
        try emit.rocks(w, b, q, q.initial);
        s.next = w.clock +| 1;
    }
}

pub fn blocked(w: *const World, b: *const Bloon, slot: u32) bool {
    const s = w.boss.actor(b);
    // Bloon.IsImmuneByTowerSet (12f2ab0) compares the originating set,
    // including child projectiles, without treating heroes as a base set.
    return b.invulnerable or (s.immunity != 0 and s.immunity == w.data.weapons[slot].category);
}

// Bloon.CalculateExtraTagDamageForArmour (12ef460). Ordinary damage
// already includes the bloon's tags. Apply a second pass only to shell
// tags, preserving the game order of additive and multiplicative bonuses.
fn armourDamage(attack: *const model.Attack, tags: u64, amount: u32) u32 {
    var points: f32 = @floatFromInt(amount);
    for (attack.modifiers) |q| {
        if (q.tags & tags == 0 or q.every and q.tags & tags != q.tags or q.invert or q.retarget or q.states.len != 0) continue;
        if (q.multiplier > 1) points *= q.multiplier;
        if (q.add > 0) points += q.add;
    }
    return @intFromFloat(@min(2_000_000_000, points));
}

fn breakArmour(w: *World, b: *Bloon, s: *state.Actor) void {
    switch (s.spec(w).behavior) {
        .Dreadbloon => |q| {
            s.speed = 1;
            s.next = none;
            b.removed &= ~(w.data.layers[b.layer].properties & ~q.properties);
        },
        .DiamondbackTail => serpent.broken(w, s),
        else => {},
    }
}

pub fn rejected(w: *World, b: *Bloon, slot: u32) void {
    const s = w.boss.actor(b);
    if (s.spec(w).behavior == .Blastapopoulos) heat.hit(w, b, s, slot, true);
}

pub fn damage(w: *World, b: *Bloon, payload: u32, slot: u32, amount: u32, projectile: bool) !u32 {
    if (amount == 0 or blocked(w, b, slot)) return 0;
    const s = w.boss.actor(b);
    const config = s.spec(w);
    if (config.behavior == .Blastapopoulos) heat.hit(w, b, s, payload, false);
    if (s.armour != 0) {
        const tags = switch (config.behavior) {
            .Dreadbloon => |q| q.tags,
            else => 0,
        };
        const points = if (tags != 0 and projectile) armourDamage(w.attack(payload), tags, amount) else amount;
        // ApplyDamageToArmour (12eef60) consumes the full hit. Credit
        // only the amount taken and discard excess rather than spilling.
        const taken = @min(s.armour, points);
        s.armour -= taken;
        w.cycles[slot].damage += taken;
        if (s.armour == 0) breakArmour(w, b, s);
        return 0;
    }
    if (config.family().segment()) return serpent.hit(w, b, s, amount);
    const reduction = if (config.behavior == .Dreadbloon) config.behavior.Dreadbloon.reduction else 0;
    return thresholds(w, b, s, @min(config.cap, amount -| reduction));
}

// HealthPercentTrigger.GetModifiedDamage (13522e0) clamps only when
// preventFallthrough is set. Damage (1351da0) compares both ratios in
// single precision, using lowestHealth so healing never replays a skull.
pub fn thresholds(w: *World, b: *Bloon, s: *state.Actor, damage_in: u32) !u32 {
    const q = s.spec(w);
    var points = damage_in;
    if (b.hp -| points >= s.lowest) return points;
    const max: f32 = @floatFromInt(s.maximum);
    const before = @as(f32, @floatFromInt(s.lowest)) / max;
    while (s.skulls < q.skulls.len) {
        const threshold = q.skulls[s.skulls];
        if (@as(f32, @floatFromInt(b.hp -| points)) / max > threshold) break;
        s.skulls += 1;
        if (threshold >= before) continue;
        if (q.prevent) points = @max(1, b.hp -| @as(u32, @intFromFloat(threshold * max)));
        try skull(w, b, s);
        if (q.prevent) break;
    }
    s.lowest = b.hp -| points;
    if (q.repeat > 0) {
        const old: u32 = @intFromFloat((1 - @as(f32, @floatFromInt(b.hp)) / max) / q.repeat);
        const new: u32 = @intFromFloat((1 - @as(f32, @floatFromInt(s.lowest)) / max) / q.repeat);
        try emit.trigger(w, b, .bleed, new -| old);
    }
    return points;
}

fn skull(w: *World, b: *Bloon, s: *state.Actor) !void {
    switch (s.spec(w).behavior) {
        .Bloonarius => {
            // PlayAnimTriggerAction.PerformAction (1313c40) installs the
            // speed-zero mutator (1312ff0) for AttkSpew's 2.5 seconds.
            s.release = w.clock +| 150;
            s.speed = 0;
            try emit.trigger(w, b, .skull, 1);
        },
        .Dreadbloon => |q| try shell(w, b, s, q, true),
        .Vortex => |q| storm.skull(w, b, s, q),
        .Phayze => |q| portal.skull(w, b, s, q),
        .Blastapopoulos => |q| try heat.skull(w, b, s, q),
        .Lych => |q| try lych.skull(w, b, s, q),
        .Diamondback => |q| try serpent.skull(w, b, s, q),
        else => {},
    }
}

pub fn advance(w: *World) !void {
    if (w.boss.next_layers) |layers| {
        w.data.layers = layers;
        w.boss.next_layers = null;
    }
    if (w.boss.flights.items.len != 0) @import("flight.zig").advance(w);
    if (w.boss.zones.items.len != 0 or w.boss.balls.items.len != 0) try heat.zones(w);
    if (w.boss.batches.items.len != 0) try emit.advance(w, null);
    for (w.bloons.items) |*b| {
        if (b.hp == 0 or b.encounter == none) continue;
        const s = w.boss.actor(b);
        switch (s.spec(w).behavior) {
            .Dreadbloon => |q| if (s.next <= w.clock and s.armour > 0) {
                try emit.rocks(w, b, q, 1);
                // SpawnBloonsUntilArmourBreaksAction.Process (1377760)
                // decrements a nonzero counter and returns before emitting.
                s.next = w.clock +| q.interval +| 1;
            },
            .Vortex => |q| storm.advance(w, b, s, q),
            .Blastapopoulos => |q| try heat.advance(w, b, s, q),
            .MiniLych => |interval| if (s.next <= w.clock) {
                try emit.trigger(w, b, .soul, 1);
                s.next = w.clock +| interval;
            },
            .Tombstone => |q| try lych.grave(w, b, s, q),
            else => {},
        }
    }
}

pub fn afterMove(w: *World, b: *Bloon) !void {
    if (b.hp == 0 or b.encounter == none) return;
    const s = w.boss.actor(b);
    switch (s.spec(w).behavior) {
        .Bloonarius => if (w.clock +| 1 >= s.release) {
            s.speed = 1;
            s.release = none;
        },
        .Vortex => |q| storm.afterMove(w, b, s, q),
        .Phayze => |q| try portal.advance(w, b, s, q),
        .Diamondback => |q| try serpent.advance(w, b, s, q),
        .Lych => |q| try lych.advance(w, b, s, q),
        else => {},
    }
    if (w.boss.batches.items.len != 0) try emit.advance(w, b.encounter);
}

pub fn motion(w: *World, b: *Bloon) f32 {
    if (b.encounter != none) return w.boss.actor(b).speed;
    return if (w.boss.wind.count() > 0) storm.speed(w, b) else 1;
}

pub fn killed(w: *World, b: *Bloon) void {
    const s = w.boss.actor(b);
    if (s.spec(w).family().main()) {
        @import("calendar.zig").death(w, b, s.spec(w).death);
        w.boss.refresh(w);
    }
    if (s.spec(w).behavior == .Diamondback) serpent.remove(w, b);
}

// BossBloonManager.BloonLeaked (1289a20) ends the game regardless of
// the health or shields still available to the player.
pub fn leaked(w: *World, b: *Bloon) bool {
    if (!w.boss.actor(b).spec(w).family().main()) return false;
    w.lives = 0;
    w.leaked = true;
    b.hp = 0;
    w.boss.failed = true;
    return true;
}
