const model = @import("../model.zig");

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
};

pub const Pulse = struct {
    attack: u32,
    tags: u64,
    include: bool,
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
};

// AbilityReduceCooldownOnLivesLost (1123110, 1123250). Multiple
// leaks in a single tick share the same remaining-cooldown threshold.
pub const Relief = struct {
    amount: f32,
    delay: f32,
    startDelayed: bool,

    pub fn reduce(self: Relief, timer: *Timer) void {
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
    barrier: ?@import("leak.zig").Barrier = null,

    pub fn validate(self: Passive, inputs: *const model.Inputs) !void {
        if (self.slot >= inputs.firing or self.timer >= inputs.timers.len or
            (self.immunity.len != 0 and self.immunity.len != inputs.layers.len)) return error.InvalidPassive;
        for (self.pulses) |p| if (p.attack >= inputs.attacks.len) return error.InvalidPassive;
    }
};

pub const Sequence = struct {
    owner: i64,
    start: u32,
    phase: u32,
    count: u32,
    seen: []const u32,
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
};
