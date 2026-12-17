//! Weapon.CalcRateFrames, CritMultiplier and life/distance sensitive rates.
const std = @import("std");
const model = @import("../catalog/model.zig");
const World = @import("../sim/world.zig").World;
const Vec = @import("../core/track.zig").Vec;

pub const Momentum = struct {
    threshold: f32,
    increase: f32,
    limit: u32,
    timeout: u32,
    cap: f32,
    amount: f32,
    pending: f32,
    quiet: u32,
    stacks: u32,
    opening: bool = false,

    pub fn hit(self: *Momentum, amount: u64) void {
        const value: f32 = @floatFromInt(amount);
        self.opening = false;
        self.pending += if (self.cap > 0) @min(self.cap, value) else value;
    }

    pub fn advance(self: *Momentum) void {
        if (self.pending > 0) {
            self.quiet = 0;
            self.amount += self.pending;
            self.pending = 0;
        } else {
            self.quiet +|= 1;
        }
        self.stacks = @intFromFloat(@min(@as(f32, @floatFromInt(self.limit)), self.amount / self.threshold));
        // DamageBasedAttackSpeed.Process (10457c0) calls UpdateRate
        // before clearing the accumulated damage at the idle deadline.
        if (!self.opening and self.quiet >= self.timeout) self.amount = 0;
    }
};

pub const Factor = struct {
    kind: enum { leak, distance, standoff, zone },
    values: [4]f32,
};
pub const Critical = struct { lower: u32, upper: u32, payload: u32 };
pub const Rules = struct {
    heat: ?Heat = null,
    minimum: f32 = 0,
    critical: ?Critical = null,
    life_rate: ?[3]f32 = null,
    life_pierce: ?[2]f32 = null,
    factors: []const Factor = &.{},
    empty_clip: bool = false,
    crit_roll: ?[4]f32 = null,
};

pub const Heat = struct { limit: u32, threshold: u32, bonus: f32, reset: u32, burn: u32, area: u32 };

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

pub const Alternate = struct { interval: u32, priority: i32, attack: u32 };

pub const Combo = struct { maximum: u32, increase: f32, reset: u32 };
pub const Streak = struct {
    id: i64,
    rule: Combo,
    count: u32 = 0,
    expires: u32 = 0,

    pub fn fired(s: *Streak, clock: u32) void {
        if (clock > s.expires) s.count = 0;
        s.count = @min(s.count +| 1, s.rule.maximum);
        s.expires = clock +| s.rule.reset;
    }
};
pub const State = struct {
    focused: bool = false,
    marked: u32 = 0,
    counts: [4]u32 = @splat(0),

    heat: u32 = 0,
    last_fire: u32 = 0,
    initial_lives: f32 = 0,
    loss_origin: f32 = 0,
    next_critical: u32 = 0,
    attempts: u32 = 0,
    pierce_fraction: f32 = 0,
    life_fraction: f32 = 0,

    // AlternateProjectile.GetAnimation (f8e240) increments each counter.
    // GetProjectile (f8e680) defers a lower-priority shot by one volley.
    pub fn choose(self: *State, options: []const Alternate) u32 {
        var selected: ?usize = null;
        for (options, 0..) |q, i| {
            self.counts[i] = if (self.counts[i] >= q.interval) 1 else self.counts[i] + 1;
            if (self.counts[i] == q.interval and (selected == null or q.priority >= options[selected.?].priority)) selected = i;
        }
        const winner = options[selected orelse return model.none];
        for (options, 0..) |q, i| {
            if (q.priority < winner.priority and self.counts[i] == q.interval) self.counts[i] -= 1;
        }
        return winner.attack;
    }

    pub fn adjust(self: *State, world: *const World, w: model.Weapon, a: *const model.Attack, point: Vec, visible: u32, started: bool) Rate {
        var seconds = a.rate;
        var changed = false;
        if (world.streak) |*s| if (s.id == w.owner and world.clock <= s.expires) {
            seconds /= 1 + s.rule.increase * @as(f32, @floatFromInt(s.count));
            changed = true;
        };
        if (world.magus) |*s| if (s.owner == w.owner and a.magus != .phoenix) {
            seconds *= s.rate();
            changed = true;
        };
        if (self.focused and a.focus_rate != 1) {
            seconds *= a.focus_rate;
            changed = true;
        }
        if (w.momentum != model.none) {
            const m = &world.momentum[w.momentum];
            if (m.stacks > 0) {
                seconds /= 1 + @as(f32, @floatFromInt(m.stacks)) * m.increase;
                changed = true;
            }
        }
        const rules = a.rules orelse return if (changed) .fromSeconds(seconds) else .{ .period = a.period, .missed = a.missed_rate };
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

    pub fn select(self: *State, world: *World, payload: u32) u32 {
        const rules = world.attack(payload).rules orelse return payload;
        const critical = rules.critical orelse return payload;
        self.attempts += 1;
        if (self.attempts > self.next_critical) {
            self.next_critical = world.rng.between(critical.lower, critical.upper + 1);
            self.attempts = 1;
        }
        return if (self.attempts == self.next_critical) critical.payload else payload;
    }

    // Weapon.Emit (f40350) accumulates per projectile. A carry adds a
    // whole hit without removing the projectile's own fractional pierce.
    pub fn emittedPierce(self: *State, pierce: f32) f32 {
        self.pierce_fraction += pierce - @trunc(pierce);
        if (self.pierce_fraction < 1) return pierce;
        self.pierce_fraction -= 1;
        return pierce + 1;
    }

    pub fn extra(self: *State, life: [2]f32, lives: f64, pierce: f32) f32 {
        const gained = std.math.clamp(@as(f32, @floatCast(lives)) - self.initial_lives, 0, life[1]);
        const bonus = gained * life[0] * pierce;
        self.life_fraction += bonus - @floor(bonus);
        const carry = self.life_fraction >= 1;
        if (carry) self.life_fraction -= 1;
        return @floor(bonus) + @as(f32, @floatFromInt(@intFromBool(carry)));
    }
};
