//! Vortex. BuffBloonSpeed applies on entry, then removes its mutator as
//! each follower reaches the boss. Skull pulses and scheduled pulses share
//! a radius but only skulls also stun towers and start the reflective shell.
const std = @import("std");
const state = @import("state.zig");
const Storm = @import("spec.zig").Storm;
const World = @import("../sim/world.zig").World;
const Bloon = @import("../bloons/bloon.zig").Bloon;
const Vec = @import("../core/track.zig").Vec;
const Shot = @import("../combat/projectile.zig").Shot;

pub fn entry(w: *World, b: *const Bloon) !void {
    if (w.data.layers[b.layer].is_boss) return;
    for (w.boss.actors.items, 0..) |*s, i| {
        if (s.spec(w).family() != .Vortex or s.bloon(w) == null) continue;
        try w.boss.wind.put(w.alloc, b.id, @intCast(i));
        return;
    }
}

// OnBloonSpawned (131f740) and Process (131f8a0) compare distance on a
// shared path and Euclidean range only for bloons on a different path.
pub fn speed(w: *World, b: *const Bloon) f32 {
    const index = w.boss.wind.get(b.id) orelse return 1;
    const s = &w.boss.actors.items[index];
    if (s.bloon(w)) |leader| {
        const q = s.spec(w).behavior.Vortex;
        const behind = if (leader.path == b.path)
            b.distance < leader.distance - q.debuff
        else
            b.pos.sub(leader.pos).len2() > q.debuff * q.debuff;
        if (behind) return q.speed;
    }
    _ = w.boss.wind.remove(b.id);
    return 1;
}

// StunTowersInRadiusAction (1332a10), SetSpeedPercentAction (13300b0).
pub fn skull(w: *World, b: *Bloon, s: *state.Actor, q: Storm) void {
    for (w.boss.roster) |*t| {
        if (t.pos.sub(b.pos).len2() > q.stun_radius * q.stun_radius) continue;
        const duration = if (t.paragon) @as(u32, @intFromFloat(@as(f32, @floatFromInt(q.stun)) * q.paragon_scale)) else q.stun;
        t.stunned_until = @max(t.stunned_until, w.clock +| duration);
        if (q.lock_sale) t.locked_until = @max(t.locked_until, t.stunned_until);
    }
    s.pulse = true;
    s.reflect = w.clock +| q.reflect;
    s.release = w.clock +| q.shield;
    s.setInvulnerable(w, b, true);
    s.speed = (q.knockback / (@as(f32, @floatFromInt(q.movement)) / 60)) / w.data.layers[b.layer].speed;
}

pub fn advance(w: *World, b: *Bloon, s: *state.Actor, q: Storm) void {
    if (s.release <= w.clock) {
        s.release = std.math.maxInt(u32);
        s.setInvulnerable(w, b, false);
        s.speed = 1;
    }
    if (!b.invulnerable and s.next <= w.clock) {
        s.next = w.clock +| q.pulse;
        s.pulse = true;
    }
}

fn approaching(component: f32, delta: f32) bool {
    if (@abs(component) <= 0.01) return true;
    if (@abs(delta) < 1) return false;
    return (component > 0) == (delta > 0);
}

// ReflectProjectile (1376630) draws one angle within 36° of the reverse
// direction. The dampening checks are signed and exclude TrackTarget.
fn reflect(w: *World, shot: *Shot, delta: Vec, scale: f32) void {
    if (!approaching(shot.dir.x, delta.x) or !approaching(shot.dir.y, delta.y)) return;
    const sample: f32 = @floatCast(w.rng.double() * 2);
    const angle = @as(f64, sample - 1) * std.math.pi / 5 + std.math.pi;
    const sin: f32 = @floatCast(@sin(angle));
    const cos: f32 = @floatCast(@cos(angle));
    shot.dir = .{ .x = shot.dir.x * cos - shot.dir.y * sin, .y = shot.dir.y * cos + shot.dir.x * sin };
    if (!w.attack(shot.attack).has(.seek)) {
        if (shot.dir.x > 0.25) shot.dir.x *= scale;
        if (shot.dir.y > 0.25) shot.dir.y *= scale;
    }
}

// Run outside the projectile iterator. Skull hits may be delivered in
// the middle of a damage pass, while it still holds shot pointers.
pub fn projectiles(w: *World, before: bool) void {
    for (w.boss.actors.items) |*s| {
        if ((!before or s.reflect < w.clock) and !s.pulse) continue;
        if (s.spec(w).family() != .Vortex) continue;
        const b = s.bloon(w) orelse continue;
        const q = s.spec(w).behavior.Vortex;
        var kept: usize = 0;
        for (w.shots.items) |*shot| {
            const delta = b.pos.sub(shot.pos);
            const d = delta.len2();
            const a = w.attack(shot.attack);
            // DestroyProjectilesInRadius (130e260) is independent of the
            // shield. CanBeReflected (fb48b0) gates both shield radii.
            if (s.pulse and d <= q.radius * q.radius and !(q.ignore_powers and a.value(.power_projectile))) continue;
            if (before and s.reflect >= w.clock and a.collidable and !a.value(.cant_be_reflected) and
                !a.value(.power_projectile) and d <= q.outer * q.outer)
            {
                if (d < q.inner * q.inner) continue;
                reflect(w, shot, delta, q.damping);
            }
            w.shots.items[kept] = shot.*;
            kept += 1;
        }
        w.shots.items.len = kept;
        s.pulse = false;
    }
}
