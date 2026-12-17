//! Weapon.CalcRateFrames, CritMultiplier and life/distance sensitive rates.
const std = @import("std");
const specs = @import("../catalog/types/timing.zig");
const model = @import("../catalog/model.zig");
const World = @import("../sim/world.zig").World;
const Vec = @import("../core/track.zig").Vec;
pub const Momentum = specs.Momentum;
pub const Factor = specs.Factor;
pub const Critical = specs.Critical;
pub const Rules = specs.Rules;
pub const Heat = specs.Heat;

pub const Rate = struct {
    period: u32,
    missed: f32,

    pub fn fromSeconds(seconds: f32) Rate {
        const frames = @max(seconds, @as(f32, 0.008333333767950535)) * 60;
        if (seconds > 0.10000000894069672) return .{ .period = @intFromFloat(model.roundEven(frames)), .missed = 0 };
        const full = @ceil(frames);
        return .{ .period = @intFromFloat(full), .missed = (full - frames) / frames };
    }
};

pub const Alternate = specs.Alternate;
pub const Combo = specs.Combo;
pub const Streak = @import("../sim/state/towers.zig").Timing.Streak;
pub const State = specs.State;

pub fn adjust(self: *State, world: *const World, w: model.Weapon, a: *const model.Attack, point: Vec, visible: u32, started: bool) Rate {
    var seconds = a.rate;
    var changed = false;
    if (world.streak) |*s| if (s.id == w.owner and world.clock <= s.expires) {
        seconds /= 1 + s.rule.increase * @as(f32, @floatFromInt(s.count));
        changed = true;
    };
    if (world.magus) |*s| if (s.owner == w.owner and a.value(.magus) != .phoenix) {
        seconds *= s.rate();
        changed = true;
    };
    if (self.focused and a.value(.focus_rate) != 1) {
        seconds *= a.value(.focus_rate);
        changed = true;
    }
    if (w.momentum != model.none) {
        const m = &world.momentum[w.momentum];
        if (m.stacks > 0) {
            seconds /= 1 + @as(f32, @floatFromInt(m.stacks)) * m.increase;
            changed = true;
        }
    }
    const rules = a.get(.rules) orelse return if (changed) .fromSeconds(seconds) else .{ .period = a.period, .missed = a.missed_rate };
    if (rules.life_rate) |life| {
        const lost = std.math.clamp(self.loss_origin - @as(f32, @floatCast(world.lives)), 0, life[1]);
        seconds /= (1 + lost * life[0]) + life[2];
    }
    for (rules.factors) |factor| {
        const v = factor.values;
        switch (factor.kind) {
            .distance => {
                if (v[1] <= 0) continue;
                const distance = @min(v[1], @sqrt(point.sub(w.pos).len2()));
                seconds *= 1 / (1 + v[1] * v[0] * (distance / v[1]));
            },
            .leak => {
                var left: f32 = std.math.inf(f32);
                var progress: f32 = 0;
                for (world.bloons.items) |b| {
                    if (b.hp == 0) continue;
                    const path = world.data.paths[b.path];
                    if (path.remaining(b.distance) >= left) continue;
                    left = path.remaining(b.distance);
                    // LeakDangerAttackSpeed.GetRate (fa0dc0) calls
                    // Bloon.PercThroughMap (12f3bc0). A large target
                    // can still be behind the spawn point when hit.
                    progress = path.progress(b.distance);
                }
                seconds /= 1 + progress * v[0];
            },
            .standoff => {
                var bonus = v[0];
                var i: u32 = 1;
                while (i < visible and bonus > 0) : (i += 1) bonus = @max(0, bonus - v[1]);
                seconds /= 1 + bonus;
            },
            .zone => {
                const d = a.reach * a.reach;
                var nearby: f32 = 0;
                for (world.data.providers) |t| {
                    if (t.owner != w.owner and t.pos.sub(w.pos).len2() <= d) nearby += 1;
                }
                seconds /= 1 + @max(0, v[0] - nearby * v[1]);
                if (v[2] != 0) {
                    var count: f32 = 0;
                    for (world.bloons.items) |b| {
                        if (b.hp != 0 and b.pos.sub(w.pos).len2() <= d) count += 1;
                    }
                    seconds /= 1 + @min(v[3], count * v[2]);
                }
            },
        }
    }
    seconds = @max(seconds, rules.minimum);
    if (rules.heat) |heat| {
        if (started) {
            if (world.tick - self.last_fire >= heat.reset) self.heat = 0;
            self.heat = @min(heat.limit, self.heat + 1);
            self.last_fire = world.tick;
            seconds /= 1 + @as(f32, @floatFromInt(self.heat)) * heat.bonus;
        }
    }
    return .fromSeconds(seconds);
}

pub fn select(self: *State, world: *World, payload: u32, double_shot: bool) u32 {
    const rules = world.attack(payload).get(.rules) orelse return payload;
    const critical = rules.critical orelse return payload;
    // SpawnDart (f42d40) passes doubleShot through Emit (f40350).
    // CritMultiplier.GetProjectile (f96120) reuses the first roll.
    if (!double_shot) {
        self.attempts += 1;
        if (self.attempts > self.next_critical) {
            self.next_critical = world.rng.between(critical.lower, critical.upper + 1);
            self.attempts = 1;
        }
    }
    return if (self.attempts >= self.next_critical) critical.payload else payload;
}
