//! MoabBarrage.Activate (1171a60) chooses up to ten living blimps
//! by danger then progress. Apply one layer of delayed damage per target.
const std = @import("std");
const World = @import("../../sim/world.zig").World;
const Bloon = @import("../../bloons/bloon.zig").Bloon;
const damage = @import("../../combat/damage.zig");

pub const Shells = struct {
    duration: u32,
    damage: u32,
    count: u32,
    immune: u32,
    modifiers: []const @import("../../catalog/model.zig").Modifier,
};

fn eligible(w: *const World, b: *const Bloon) bool {
    return b.hp != 0 and !b.invulnerable and w.data.layers[b.layer].moab;
}

pub fn available(w: *const World) bool {
    for (w.bloons.items) |*b| if (eligible(w, b)) return true;
    return false;
}

const Target = struct {
    index: usize,
    danger: f32,
    progress: f32,
    fn better(a: Target, b: Target) bool {
        if (a.danger != b.danger) return a.danger > b.danger;
        return a.progress > b.progress;
    }
};

pub const Spec = struct {
    duration: u32,
    targets: u32,
    attack: u32,
    interval: u32,
    initial: u32,
    jitter: u32,
    missiles: u32,

    pub fn validate(q: Spec, count: usize) !void {
        if (q.attack >= count or q.interval == 0 or q.targets == 0 or q.targets > 10 or q.missiles == 0 or q.duration == 0) return error.InvalidBarrage;
    }

    pub fn fire(q: *const Spec, w: *World, slot: u32) !void {
        var targets: [10]Target = undefined;
        var n: usize = 0;
        for (w.bloons.items, 0..) |*b, i| {
            if (!eligible(w, b)) continue;
            const path = w.data.paths[b.path];
            const t = Target{ .index = i, .danger = w.data.layers[b.layer].danger, .progress = path.progress(b.distance) };
            var j = n;
            while (j > 0 and t.better(targets[j - 1])) : (j -= 1) {
                if (j < q.targets) targets[j] = targets[j - 1];
            }
            if (j < q.targets) {
                targets[j] = t;
                n = @min(n + 1, q.targets);
            }
        }
        for (targets[0..n]) |t| {
            // Initialise (1358180) draws the delay once. CheckExplosionTick
            // (1357ac0) follows the missile by a full interval.
            const delay = w.rng.between(0, q.jitter);
            w.bloons.items[t.index].barrage = .{ .attack = q.attack, .interval = q.interval, .slot = slot, .next = w.clock +| q.initial +| delay +| q.interval, .end = w.clock +| q.duration, .remaining = q.missiles };
        }
    }
};

pub const Active = struct {
    attack: u32,
    interval: u32,
    slot: u32,
    next: u32,
    end: u32,
    remaining: u32,

    pub fn update(a: *Active, w: *World, i: usize) !void {
        const b = &w.bloons.items[i];
        if (w.clock >= a.end) {
            b.barrage = null;
            return;
        }
        if (w.clock < a.next or b.hp == 0) return;
        const attack = a.attack;
        const slot = a.slot;
        const payload = w.attack(attack);
        a.next +|= a.interval;
        a.remaining -= 1;
        if (a.remaining == 0) b.barrage = null;
        if (b.properties(w.data.layers[b.layer]) & payload.immune == 0)
            try damage.degrade(w, null, i, attack, slot, payload.damage +| b.bonus, &.{});
    }
};
