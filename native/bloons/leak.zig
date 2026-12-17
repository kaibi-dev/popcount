//! OnPreLivesLost passives run while the escaping bloon is still live.
//! The cancellation check precedes actual loss and OnBloonLeaked callbacks.
const std = @import("std");
const World = @import("../sim/world.zig").World;
const Match = @import("../sim/match.zig").Match;
const Bloon = @import("bloon.zig").Bloon;
const model = @import("../catalog/model.zig");
const Emission = @import("../combat/projectile.zig").Emission;

pub const Barrier = struct {
    attack: u32,
    offset: f32,
    chance: f32,
    duration: u32,
    reduction: f32,
    cancel: u32,
    filter: model.Filter,

    pub fn valid(q: Barrier, count: usize) bool {
        return q.attack < count and q.duration > 0 and q.chance >= 0 and q.chance <= 1 and q.reduction >= 0 and q.reduction <= 1;
    }

    // SingleEmissionAtTrackExit.Initialise (f3dee0) uses the last visible,
    // vulnerable point on the path (12ae1e0), offset toward its entrance.
    pub fn fire(q: Barrier, w: *World, slot: u32) !void {
        if (q.chance > 0 and w.rng.double() < 1 - q.chance) return;
        for (w.data.paths, w.caches) |path, cache| {
            if (!path.enabled or path.next.len != 0) continue;
            const distance = @max(0, path.exitDistance(cache) - q.offset);
            const shot = Emission{
                .weapon = slot,
                .attack = q.attack,
                .pos = if (cache.count > 0) cache.sample(distance) else path.point(cache, distance),
                .height = cache.height(distance),
            };
            try shot.release(w);
        }
    }
};

// AbilityCancelLeak.CancelLeak (1121270), LeakDamageMultiplier.CheckMutator
// (116c360) and Bloon.Leaked (12f2f80). An intercepted enemy remains on
// the path and moves back one unit. No pop or loss event is generated.
pub fn check(w: *World, b: *Bloon) ?f32 {
    var scale: f32 = 1;
    for (w.data.passives) |p| {
        const q = p.barrier orelse continue;
        const time = w.timers[p.timer].last_used;
        if (time < 0) continue;
        const age = w.tick -| @as(u32, @intCast(time));
        if (age < q.cancel) {
            b.distance = @max(0, b.distance - 1);
            return null;
        }
        if (age < q.duration and q.filter.allows(w.data.layers[b.layer], b, w)) scale *= q.reduction;
    }
    return scale;
}

pub const Heal = struct { interval: u32, amount: f32, cap: f32 };
pub const State = struct {
    due: u32 = 0,
    left: f32 = 0,
};

pub const Recovery = struct {
    owner: i64,
    spec: Heal,
    state: State,

    // HealLeakOverTime.OnLeak (10551c0) replaces an unfinished recovery
    // with the latest health loss. Absorbed damage does not restore lives.
    pub fn lost(q: *Recovery, w: *World, amount: f64) void {
        q.state.left = @min(q.spec.cap, @as(f32, @floatCast(amount)));
        q.state.due = w.tick +| q.spec.interval;
    }

    pub fn advance(q: *Recovery, w: *World) void {
        if (q.state.due > w.tick or q.state.left <= 0 or w.lives <= 0) return;
        const amount = @min(q.spec.amount, q.state.left);
        @import("../economy/economy.zig").Economy.addLives(w, amount);
        q.state.left -= amount;
        q.state.due = w.tick +| q.spec.interval;
    }
};

pub fn bind(m: *const Match, w: *World) void {
    for (m.towers.items) |*t| {
        if (t.lifted) continue;
        const p = m.profile(t);
        if (p.blowback > 0) w.blowback = @max(w.blowback, p.blowback);
        if (p.heal) |spec| w.recovery = .{ .owner = t.id, .spec = spec, .state = t.recovery };
    }
}
