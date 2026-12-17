//! Encounter data from the boss BloonModel and its behaviors. Only the
//! referenced models enter a catalog. Runtime layer references are resolved
//! once at ingest so per-frame code has no JSON or name resolution.
const std = @import("std");
const none = std.math.maxInt(u32);

pub const Family = enum {
    Bloonarius,
    Dreadbloon,
    Vortex,
    Phayze,
    Blastapopoulos,
    Lych,
    Diamondback,
    DreadRockBloon,
    MiniLych,
    Tombstone,
    DiamondbackHead,
    DiamondbackMiddle,
    DiamondbackTail,
    DiamondBloon,

    pub fn main(k: Family) bool {
        return switch (k) {
            .Bloonarius, .Dreadbloon, .Vortex, .Phayze, .Blastapopoulos, .Lych, .Diamondback => true,
            else => false,
        };
    }

    pub fn segment(k: Family) bool {
        return k == .DiamondbackHead or k == .DiamondbackMiddle or k == .DiamondbackTail;
    }
};

pub const Event = enum { skull, bleed, small, large, head, body, regular, rush, soul };

pub const Spawn = struct {
    event: Event,
    layers: []const u32,
    count: u32,
    interval: f32,
    ahead: f32,
    min: f32,
    max: f32,
    animation: u32,
    protected: bool,

    pub fn due(q: Spawn, index: u32) u32 {
        return 1 + @as(u32, @intFromFloat(@as(f32, @floatFromInt(index)) * q.interval * 60));
    }
};

pub const Shell = struct {
    amount: u32,
    speed: f32,
    reduction: u32,
    tags: u64,
    properties: u32,
    immunities: []const u32,
    rocks: u32,
    interval: u32,
    initial: u32,
    on_spawn: bool,
    inherit: bool,
};

pub const Storm = struct {
    stun_radius: f32,
    stun: u32,
    paragon_scale: f32,
    lock_sale: bool,
    knockback: f32,
    movement: u32,
    shield: u32,
    pulse: u32,
    radius: f32,
    ignore_powers: bool,
    reflect: u32,
    inner: f32,
    outer: f32,
    damping: f32,
    speed: f32,
    debuff: f32,
};

pub const Portal = struct {
    shield: u32,
    shield_speed: f32,
    speeds: []const f32,
    dash: f32,
    distance: f32,
    delay: u32,
    interval: u32,
    restore: u32,
    throw_interval: u32,
    throw_min: f32,
    throw_max: f32,
    throw_speed: f32,
    add_camo: bool,
};

pub const Fire = struct {
    limit: f32,
    heat_delay: u32,
    effect: u32,
    immune: f32,
    hit: f32,
    idle_time: u32,
    ability_added: f32,
    passive: f32,
    idle: f32,
    ice: f32,
    burn: u32,
    decay: f32,
    stun: u32,
    ability_heat: f32,
    exceptions: []const []const u8,
    full: bool,
    add: f32,
    range: f32,
    cooldown: f32,
    clear: u32,
    rock_delay: u32,
    rock_radius: f32,
    rock_count: u32,
    rock_time: u32,
    projectile_speed: f32,
    projectile_stun: u32,
    pool_time: u32,
    pool_radius: f32,
    rate: f32,
    pool_range: f32,
    targeting: []const Aim,
    heat_levels: []const f32,
    pub const Aim = enum { Close, Far, Expensive };
};

pub const Lych = struct {
    drain: Clock,
    regrow: Clock,
    grave: Clock,
    after_drain: u32,
    tombstone: u32,
    grave_hp: u32,
    moab_hp: u32,
    bfb_hp: u32,
    zomg_hp: u32,
    grave_speed: f32,
    grave_offset: f32,
    ghost_speed: f32,
    radius: f32,
    stun: u32,
    ignored: []const []const u8,
    always: []const []const u8,
    no_heal: []const []const u8,
    destroyed: []const []const u8,
    heal: f32,
    increase: f32,
    worth: f32,

    pub const Clock = struct { interval: u32, initial: u32, exit: u32 };
};

pub const Grave = struct { initial: u32, interval: u32, rush: u32, destroy: u32 };

pub const Serpent = struct {
    head: u32,
    body: u32,
    tail: u32,
    segments: u32,
    spacing: f32,
    head_spacing: f32,
    tail_spacing: f32,
    regenerate: u32,
    pause: u32,
    bleed: f32,
    shield: f32,
    multiplier: f32,
    intro: bool,
};

pub const Behavior = union(Family) {
    Bloonarius: void,
    Dreadbloon: Shell,
    Vortex: Storm,
    Phayze: Portal,
    Blastapopoulos: Fire,
    Lych: Lych,
    Diamondback: Serpent,
    DreadRockBloon: void,
    MiniLych: u32,
    Tombstone: Grave,
    DiamondbackHead: void,
    DiamondbackMiddle: void,
    DiamondbackTail: void,
    DiamondBloon: void,
};

pub const Spec = struct {
    behavior: Behavior,
    tier: u8,
    elite: bool,
    intro: u32 = 0,
    death: u32 = 0,
    skulls: []const f32 = &.{},
    prevent: bool = false,
    repeat: f32 = 0,
    pierce: f32 = 0,
    cap: u32 = none,
    spawns: []const Spawn = &.{},

    pub fn family(s: *const Spec) Family {
        return std.meta.activeTag(s.behavior);
    }

    pub fn validate(s: *const Spec, layers: usize) !void {
        if (s.tier > 5 or (s.family().main() and (s.tier == 0 or s.skulls.len == 0))) return error.InvalidBoss;
        var prev: f32 = 1;
        for (s.skulls) |pct| {
            if (!(pct < prev and pct > 0)) return error.InvalidBossThreshold;
            prev = pct;
        }
        if (s.repeat != 0 and !(s.repeat >= 0.0001 and s.repeat < 1)) return error.InvalidBossThreshold;
        for (s.spawns) |q| {
            if (q.layers.len == 0 or q.count == 0 or q.count > 65536 or !(q.interval >= 0 and q.interval < 600)) return error.InvalidBossSpawn;
            if (!(q.min >= 0 and q.min <= q.max and q.max <= 1)) return error.InvalidBossSpawn;
            for (q.layers) |child| if (child >= layers) return error.InvalidBossSpawn;
        }
        switch (s.behavior) {
            .Dreadbloon => |q| if (q.immunities.len != s.skulls.len + 1 or q.rocks >= layers or q.interval == 0 or q.amount == 0 or q.initial > 1024) return error.InvalidBossArmour,
            .Vortex => |q| if (q.pulse == 0 or q.movement == 0 or q.inner > q.outer) return error.InvalidBossStorm,
            .Phayze => |q| if (q.interval == 0 or q.throw_interval == 0 or q.speeds.len != s.skulls.len) return error.InvalidBossPortal,
            .Lych => |q| if (q.tombstone >= layers or q.grave.interval == 0 or q.regrow.interval == 0 or q.drain.interval == 0) return error.InvalidLych,
            .Blastapopoulos => |q| if (q.limit <= 0 or q.clear == 0 or q.targeting.len == 0 or q.projectile_speed <= 0 or q.rock_count > 1024) return error.InvalidBossHeat,
            .Diamondback => |q| if (q.head >= layers or q.body >= layers or q.tail >= layers or q.segments > 512 or q.bleed <= 0) return error.InvalidSerpent,
            .MiniLych => |interval| if (interval == 0) return error.InvalidLych,
            .Tombstone => |q| if (q.interval == 0 or q.rush == 0) return error.InvalidLych,
            else => {},
        }
    }
};
