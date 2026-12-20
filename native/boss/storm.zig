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
        _ = speed(w, b);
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
        if (w.clock % 15 != 0 and (s.speed >= 0 or w.clock % 5 != 0)) return q.speed;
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
    // SetSpeedPercentAction.ChangeSpeed (13300b0) installs a timed
    // mutator. The hit frame consumes its first movement turn.
    s.release = w.clock +| q.shield -| 1;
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
    shot.dir = reflected(shot.dir, sample, if (w.attack(shot.attack).has(.seek)) 1 else scale);
}

fn reflected(incoming: Vec, sample: f32, scale: f32) Vec {
    const angle = @as(f64, sample - 1) * std.math.pi / 5 + std.math.pi;
    const sin: f32 = @floatCast(@sin(angle));
    const cos: f32 = @floatCast(@cos(angle));
    var out = Vec{ .x = incoming.x * cos - incoming.y * sin, .y = incoming.y * cos + incoming.x * sin };
    if (out.x > 0.25) out.x *= scale;
    if (out.y > 0.25) out.y *= scale;
    return out;
}

// TimeTrigger (13783a0) and DestroyProjectilesInRadiusAction (130e260)
// exhaust the post-collision factory. Children enter after this iterator.
pub fn projectiles(w: *World) !void {
    for (w.boss.actors.items) |*s| {
        if (!s.pulse or s.spec(w).behavior != .Vortex) continue;
        const b = s.bloon(w) orelse continue;
        const q = s.spec(w).behavior.Vortex;
        try w.shot_factory.shots(w.alloc, w.shots.items, w.tick, false);
        var order = w.shot_factory.order(w.shots.items.len);
        while (order.next()) |i| {
            const shot = &w.shots.items[i];
            if (shot.ttl == 0 or shot.pierce == 0) continue;
            if (b.pos.sub(shot.pos).len2() <= q.radius * q.radius and !(q.ignore_powers and w.attack(shot.attack).value(.power_projectile))) {
                try @import("../combat/projectile.zig").trigger(shot, w, .exhaust, null, false);
                shot.ttl = 0;
                shot.travel_due = false;
            }
        }
        s.pulse = false;
    }
}

// ReflectProjectilesInRadiusAction.Process (1376170) checks in factory
// order, using the new boss position and the projectile's old position.
pub fn afterMove(w: *World, b: *Bloon, s: *state.Actor, q: Storm) void {
    if (!s.pulse and s.reflect < w.clock) return;
    var order = w.shot_factory.order(w.shots.items.len);
    while (order.next()) |index| {
        const shot = &w.shots.items[index];
        if (shot.ttl == 0 or shot.pierce == 0) continue;
        const delta = b.pos.sub(shot.pos);
        const d = delta.len2();
        const a = w.attack(shot.attack);
        const pulse = s.pulse and d <= q.radius * q.radius and !(q.ignore_powers and a.value(.power_projectile));
        const shield = s.reflect >= w.clock and a.collidable and !a.value(.cant_be_reflected) and !a.value(.power_projectile) and d <= q.outer * q.outer;
        if (pulse or (shield and d < q.inner * q.inner)) {
            shot.ttl = 0;
            shot.travel_due = false;
        } else if (shield) {
            reflect(w, shot, delta, q.damping);
        }
    }
    s.pulse = false;
}

test "Vortex rotates both original components before signed damping" {
    const reflected_dir = reflected(.{ .x = -1, .y = 0 }, 0, 0.6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.4854102), reflected_dir.x, 0.000001);
    try std.testing.expectApproxEqAbs(@as(f32, -0.58778525), reflected_dir.y, 0.000001);
    try std.testing.expect(!approaching(reflected_dir.x, -10));
    try std.testing.expect(approaching(0, -10));
}
