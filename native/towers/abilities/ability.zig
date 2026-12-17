//! Ability.Process uses active-round time. Ability weapons share the normal
//! projectile pipeline but fire before movement and the ordinary tower pass.
const std = @import("std");
const model = @import("../../catalog/model.zig");
const World = @import("../../sim/world.zig").World;
const Point = @import("../../bloons/bloon.zig").Point;

pub const Timer = struct {
    remaining: f32,
    charges: u32,
    extra: u32,
    cooldown: u32,
    bonus: f32,
    enabled: bool,
    uses_round: u32 = 0,
    uses_game: u32 = 0,
    until: u32 = 0,
    last_used: i32 = -1,
    overfill: ?[2]f32 = null,
    scrapper: u32 = model.none,
    cooldown_on_use: f32 = 0,

    pub fn scale(self: *const Timer, current: ?*const World) f32 {
        var bonus = self.bonus;
        if (current) |world| if (self.overfill) |rates| {
            if (self.scrapper >= world.data.scrappers.len) return 1 - @min(0.7, bonus);
            const setup = world.data.scrappers[self.scrapper];
            const capacity: f32 = @floatFromInt(setup.capacity);
            const extra = world.scrappers[self.scrapper].scrap - capacity;
            const maximum = setup.max_scrap - capacity;
            if (extra > 0 and maximum > 0) {
                const multiplier = @trunc(extra / maximum / rates[0] * 100);
                bonus += multiplier * (rates[1] / 100);
            }
        };
        return 1 - @min(0.7, bonus);
    }

    fn advance(self: *Timer, world: *const World) void {
        if (!self.enabled or (self.remaining <= 0 and self.charges >= self.extra)) return;
        self.remaining -= 1 / self.scale(world);
        if (self.remaining > 0) return;
        if (self.charges < self.extra) {
            self.charges += 1;
            self.remaining = @floatFromInt(self.cooldown);
        } else self.remaining = 0;
    }
};

pub const Pulse = struct {
    attack: u32,
    tags: u64,
    include: bool,

    pub fn fire(self: Pulse, world: *World, slot: u32) !void {
        // Each DamageAll pass sees the children exposed by earlier passes.
        // Preserve indices across splits that may grow the enemy list.
        const amount = world.attack(self.attack).damage;
        for (0..world.bloons.items.len) |i| {
            const b = &world.bloons.items[i];
            if (b.hp == 0 or (world.data.layers[b.layer].tags & self.tags != 0) != self.include) continue;
            try @import("../../combat/damage.zig").degrade(world, null, i, self.attack, slot, amount, &.{});
        }
    }
};

pub const Event = enum { pre, leak, lost, end };

pub const Bounty = struct {
    const Vec = @import("../../core/track.zig").Vec;
    base: f32,
    cap: f32,
    radius: f32,
    members: []const Member,
    bad: f32,
    boss: f32,
    tree: f32,
    pub const Member = struct { pos: Vec, amount: f32 };

    pub fn pay(self: Bounty, world: *World, slot: u32) void {
        self.issue(world, slot, 1);
    }

    fn issue(self: Bounty, world: *World, slot: u32, multiplier: f32) void {
        if (multiplier <= 0) return;
        var amount = self.base;
        const origin = world.data.weapons[slot].pos;
        for (self.members) |m| {
            if (m.pos.sub(origin).len2() < self.radius * self.radius) amount += m.amount;
        }
        if (self.tree != 0) {
            const owner = world.data.weapons[slot].owner;
            for (world.sentries.items) |*tree| {
                if (world.data.weapons[tree.slot].owner == owner and tree.expires > world.tick and
                    tree.pos.sub(origin).len2() < self.radius * self.radius) amount += self.tree;
            }
        }
        amount = @min(self.cap, amount) * multiplier;
        world.cycles[slot].earned += amount;
        world.economy.receive(world, amount * world.data.economy.multiplier);
    }
};

// CashPerTowerInRange.OnBadPopped (1155e10) and OnBossSkull (1155e70)
// invoke just this behavior. They neither grant a life nor reset the ability.
pub fn bountyEvent(world: *World, boss: bool) void {
    for (world.data.passives) |p| {
        const q = p.bounty orelse continue;
        if (!world.timers[p.timer].enabled or p.delayed_until > world.clock) continue;
        q.issue(world, p.slot, if (boss) q.boss else q.bad);
    }
}

// AbilityReduceCooldownOnLivesLost (1123110, 1123250). Multiple
// leaks in a single tick share the same remaining-cooldown threshold.
pub const Relief = struct {
    amount: f32,
    delay: f32,
    startDelayed: bool,

    fn reduce(self: Relief, timer: *Timer) void {
        if (timer.cooldown_on_use - timer.remaining < self.delay) return;
        timer.remaining = @min(@as(f32, @floatFromInt(timer.cooldown)), timer.remaining - self.amount);
        timer.cooldown_on_use = timer.remaining;
    }
};

pub const Passive = struct {
    timer: u32,
    slot: u32,
    events: []const Event,
    pulses: []const Pulse,
    duration: u32,
    immunity: []const bool,
    turbo: bool,
    delayed_until: u32,
    round_limit: u32,
    game_limit: u32,
    shared: u32,
    cost: f64,
    restricted: bool,
    lives: f32 = 0,
    bounty: ?Bounty = null,
    relief: ?Relief = null,
    barrier: ?@import("../../bloons/leak.zig").Barrier = null,

    pub fn validate(self: Passive, inputs: *const model.Inputs) !void {
        if (self.slot >= inputs.firing or self.timer >= inputs.timers.len or
            (self.immunity.len != 0 and self.immunity.len != inputs.layers.len)) return error.InvalidPassive;
        for (self.pulses) |p| if (p.attack >= inputs.attacks.len) return error.InvalidPassive;
    }

    fn ready(self: Passive, world: *const World, t: Timer) bool {
        return t.enabled and self.delayed_until <= world.clock and t.until <= world.clock and
            (t.remaining <= 0 or t.charges > 0) and world.lives > self.cost and
            (self.round_limit == 0 or t.uses_round < self.round_limit) and
            (self.game_limit == 0 or t.uses_game < self.game_limit) and
            (!self.restricted or world.frame < 10800);
    }
};

pub fn blocks(world: *const World, layer: u32) bool {
    for (world.data.passives) |p| {
        if (p.immunity.len > 0 and p.immunity[layer] and world.timers[p.timer].until > world.clock) return true;
    }
    return false;
}

pub fn trigger(world: *World, event: Event) !void {
    try triggerNearby(world, event, null, 0);
}

pub fn triggerNearby(world: *World, event: Event, origin: ?@import("../../core/track.zig").Vec, reach: f32) !void {
    for (world.data.passives) |p| {
        if (origin) |point| {
            if (!@import("../support.zig").within(world.data.weapons[p.slot].pos, point, reach)) continue;
        }
        const timer = &world.timers[p.timer];
        if (event == .pre) if (p.relief) |q| q.reduce(timer);
        if (std.mem.indexOfScalar(Event, p.events, event) == null or !p.ready(world, timer.*)) continue;
        if (timer.charges != 0) timer.charges -= 1 else timer.remaining = @floatFromInt(timer.cooldown);
        timer.uses_round += 1;
        timer.uses_game += 1;
        timer.last_used = @intCast(world.tick);
        world.lives -= p.cost;
        if (p.barrier) |q| try q.fire(world, p.slot);
        if (p.bounty) |bonus| bonus.pay(world, p.slot);
        if (p.lives != 0) @import("../../economy/economy.zig").Economy.addLives(world, p.lives);
        if (p.duration > 0) timer.until = world.clock +| p.duration;
        if (p.shared != 0) {
            for (world.data.passives) |other| {
                if (other.shared != p.shared) continue;
                const linked = &world.timers[other.timer];
                linked.remaining = @min(@as(f32, @floatFromInt(linked.cooldown)), timer.remaining);
            }
        }
        for (p.pulses) |pulse| try pulse.fire(world, p.slot);
        if (p.turbo) world.rebind = true;
    }
}

pub const Sequence = struct {
    owner: i64,
    start: u32,
    phase: u32,
    count: u32,
    seen: []const u32,

    // MarkedToPop.Process checks reload before changing phases. When a
    // phase ends, the next weapon can select and fire in this same tick.
    fn process(self: *Sequence, world: *World, slot: u32, t: Trigger) !void {
        if (t.phase != self.phase or world.cycles[slot].ready > world.tick) return;
        const w = world.data.weapons[slot];
        const a = world.attack(w.attack);
        if (world.clock -| self.start < t.limit) {
            if (@import("../../bloons/bloon.zig").selectUnmarked(world, w, a, null, null, self.seen)) |target| {
                const ids = try world.alloc.alloc(u32, self.seen.len + 1);
                @memcpy(ids[0..self.seen.len], self.seen);
                ids[self.seen.len] = target.id;
                self.seen = ids;
                try world.cycles[slot].advance(world, slot, .{ .id = target.id });
                return;
            }
        }
        self.phase += 1;
        self.start = world.clock;
        self.seen = &.{};
    }
};

pub const Trigger = struct {
    sequence: u32 = model.none,
    phase: u32 = 0,
    limit: u32 = 0,
    start: u32,
    end: u32,
    automatic: bool,
    main_rotation: bool,
    spin: f32,

    pub fn aim(self: Trigger, world: *const World, w: model.Weapon) ?Point {
        if (!self.automatic) return null;
        const rotation = if (self.main_rotation)
            world.controls[w.control].angle
        else
            @as(f32, @floatFromInt(world.clock -| self.start)) * self.spin;
        return .{ .pos = w.pos, .height = w.height, .rotation = rotation };
    }
};

pub fn advance(world: *World) !void {
    for (world.timers) |*timer| timer.advance(world);
    try fire(world, null);
}

pub fn fire(world: *World, key: ?u32) !void {
    for (world.cycles[0..world.data.early], 0..) |*cycle, i| {
        const w = world.data.weapons[i];
        if (key) |id| if (w.slot & 0xfffffe00 != id) continue;
        const activation = w.activation.?;
        if (world.clock < w.muted_until or world.clock >= activation.end) continue;
        if (activation.sequence != model.none) {
            try world.sequences[activation.sequence].process(world, @intCast(i), activation);
        } else try cycle.advance(world, @intCast(i), null);
    }
}
