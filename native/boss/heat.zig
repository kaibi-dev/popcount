//! Blastapopoulos. Damage, abilities and skulls all feed one heat meter.
//! Fireballs retain a target while in flight and lock selling until impact.
const std = @import("std");
const model = @import("../catalog/model.zig");
const state = @import("state.zig");
const Fire = @import("spec.zig").Fire;
const World = @import("../sim/world.zig").World;
const Bloon = @import("../bloons/bloon.zig").Bloon;
const Match = @import("../sim/match.zig").Match;
const Actor = state.Actor;
const Timer = @import("../towers/abilities/ability.zig").Timer;

pub fn begin(w: *World, s: *Actor, q: Fire) void {
    s.next = w.clock +| q.clear;
    if (q.full) _ = add(w, s, q, q.limit);
    w.boss.refresh(w);
}

fn delay(timer: *Timer, q: Fire) void {
    const max: f32 = @floatFromInt(timer.cooldown);
    timer.remaining = @min(max * 2, timer.remaining + q.ability_added * 60);
}

// AddHeat (13727b0) and PerformHeatActions (1373550) ignore further
// hits while active or cooling. The activation delay caps at two uses.
fn add(w: *World, s: *Actor, q: Fire, points: f32) bool {
    if (w.clock < s.heat.cooldown) return false;
    s.heat.last_hit = w.clock;
    s.heat.value = std.math.clamp(s.heat.value + points, 0, q.limit);
    if (s.heat.value < q.limit) return false;
    s.heat.active_until = w.clock +| q.effect +| 1;
    s.heat.cooldown = s.heat.active_until +| q.heat_delay;
    for (w.boss.roster) |*t| t.stunned_until = @max(t.stunned_until, w.clock +| q.stun);
    for (w.timers) |*timer| delay(timer, q);
    return true;
}

// OverheatTrigger tests the original projectile immunity bits
// (1372c70) rather than the category of the originating tower.
pub fn hit(w: *World, _: *Bloon, s: *Actor, payload: u32, immune: bool) void {
    const q = s.spec(w).behavior.Blastapopoulos;
    const flags = if (immune) 0 else w.attack(payload).immune;
    const points = if (flags & 4 != 0) -q.ice else if (immune or flags & 8 != 0) q.immune else q.hit;
    _ = add(w, s, q, points);
}

pub fn ability(m: *Match, shop: u32, cooldown: u32) void {
    const tower = m.data().shop[shop];
    if (tower.category == 64) return;
    const w = if (m.world) |*world| world else return;
    outer: for (w.boss.actors.items) |*s| {
        if (s.spec(w).behavior != .Blastapopoulos or s.bloon(w) == null) continue;
        const q = s.spec(w).behavior.Blastapopoulos;
        for (q.exceptions) |name| if (std.mem.eql(u8, name, tower.name)) continue :outer;
        const seconds = @as(f32, @floatFromInt(cooldown)) / 60;
        if (add(w, s, q, seconds * q.ability_heat)) {
            // An action also updates the match-side timers. Binding the
            // next world will use those as the source of truth.
            for (m.abilities.slots.items) |*slot| delay(&slot.timer, q);
        }
    }
}

fn target(w: *World, b: *const Bloon, aim: Fire.Aim) ?i64 {
    var choice: ?i64 = null;
    var current: f32 = 0;
    outer: for (w.boss.roster) |t| {
        for (w.boss.balls.items) |p| {
            if (p.target == t.owner and p.owner == b.encounter) continue :outer;
        }
        const score = switch (aim) {
            .Expensive => t.worth,
            .Close => -t.pos.sub(b.pos).len2(),
            .Far => t.pos.sub(b.pos).len2(),
        };
        if (choice == null or score > current) {
            current = score;
            choice = t.owner;
        }
    }
    return choice;
}

pub fn skull(w: *World, b: *Bloon, s: *Actor, q: Fire) !void {
    // ShootFireballs (13110e0) counts thresholds BEFORE AddHeatAction.
    const percent = s.heat.value / q.limit * 100;
    for (q.heat_levels, 0..) |threshold, i| {
        if (percent < threshold) break;
        const id = target(w, b, q.targeting[i % q.targeting.len]) orelse break;
        try w.boss.balls.append(w.alloc, .{ .owner = b.encounter, .target = id, .pos = b.pos });
    }
    _ = add(w, s, q, q.limit * q.add);
    s.setInvulnerable(w, b, true);
    s.speed = 0;
    s.release = w.clock +| q.rock_delay;
}

pub fn zones(w: *World) !void {
    var keep: usize = 0;
    const pools = &w.boss.zones;
    for (pools.items) |p| {
        if (w.clock >= p.expires) {
            w.boss.refresh(w);
            continue;
        }
        pools.items[keep] = p;
        keep += 1;
    }
    pools.items.len = keep;
    keep = 0;
    const shots = &w.boss.balls;
    for (shots.items) |p| {
        const t = w.boss.lookup(p.target) orelse continue;
        const q = w.boss.actors.items[p.owner].spec(w).behavior.Blastapopoulos;
        const delta = t.pos.sub(p.pos);
        const d = delta.len2();
        if (d <= q.projectile_speed * q.projectile_speed) {
            t.stunned_until = @max(t.stunned_until, w.clock +| q.projectile_stun);
            try pools.append(w.alloc, .{
                .pos = t.pos,
                .radius = q.pool_radius,
                .expires = w.clock +| q.pool_time,
                .rate = q.rate,
                .range = q.pool_range,
            });
            w.boss.refresh(w);
            continue;
        }
        var next = p;
        next.pos = p.pos.add(delta.scaled(q.projectile_speed / @sqrt(d)));
        shots.items[keep] = next;
        keep += 1;
    }
    shots.items.len = keep;
}

pub fn advance(w: *World, b: *Bloon, s: *Actor, q: Fire) !void {
    // OverheatTrigger.Process (1373d00). Passive decay uses the newly
    // reduced heat value, then cooldown removes a fixed fraction.
    if (w.clock >= s.heat.active_until and s.heat.value > 0) {
        const h = &s.heat;
        if (w.clock >= h.last_hit +| q.idle_time) {
            h.value = @max(0, h.value - q.idle);
        } else {
            h.value = @max(0, h.value - q.passive);
            h.value = @max(0, h.value - (h.value / q.limit * 100) / q.decay * q.passive);
        }
        if (w.clock < h.cooldown) h.value = @max(0, h.value - q.limit / @as(f32, @floatFromInt(q.heat_delay)));
    }
    if (s.next <= w.clock and !b.invulnerable) {
        s.next = w.clock +| q.clear;
        var n: usize = 0;
        for (b.effects) |effect| {
            if (w.data.effects[effect.spec].dot != model.none) continue;
            n += 1;
        }
        if (n != b.effects.len) {
            const kept = try w.alloc.alloc(@import("../bloons/status.zig").Active, n);
            var i: usize = 0;
            for (b.effects) |effect| {
                if (w.data.effects[effect.spec].dot != model.none) continue;
                kept[i] = effect;
                i += 1;
            }
            b.effects = kept;
            @import("../bloons/status.zig").refresh(b, w);
        }
    }
    if (s.release <= w.clock) {
        s.setInvulnerable(w, b, false);
        s.release = model.none;
        s.speed = 1;
        // CreatePropsOnBloonAction.SpawnPropsInCircle (130d700) draws
        // once per rock for orientation on the synchronized stream.
        for (0..q.rock_count) |_| _ = w.rng.double();
    }
}

pub fn burn(w: *const World, shot: *@import("../combat/projectile.zig").Shot) void {
    for (w.boss.actors.items) |*s| {
        if (s.heat.active_until <= w.clock or s.bloon(w) == null) continue;
        const q = s.spec(w).behavior.Blastapopoulos;
        if (shot.step > 0) shot.ttl = @min(shot.ttl, q.burn);
    }
}
