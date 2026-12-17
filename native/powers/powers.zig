//! Catalog definitions for AbilityModel and its behavior list. Effects are
//! tagged so unsupported behaviors can remain explicit in a compiled catalog.
const model = @import("../catalog/model.zig");
const graph = @import("../catalog/catalog.zig");
const ability = @import("../towers/abilities/ability.zig");

pub const Spec = struct {
    key: []const u8,
    name: []const u8,
    cooldown: f32,
    between: bool,
    cost: f32,
    enabled: bool,
    addedViaUpgrade: ?[]const u8,
    passive: []const ability.Event,
    shared: bool,
    roundLimit: i32,
    gameLimit: i32,
    extra: u32,
    startReady: bool,
    scale: f32,
    reset: bool,
    restricted: bool,
    hidden: bool,
    sharedWith: []const []const u8,
    overfill: ?[2]f32,
    effects: []const Effect,
    missing: []const []const u8,
    interval: u32 = 0,
    toggle: ?bool = null,
    linked: []const []const u8 = &.{},
    pet: ?u32 = null,
    counterpart: ?[]const u8 = null,
    blocked: []const []const u8 = &.{},

    pub fn frames(s: *const Spec) u32 {
        return @intFromFloat(@max(0, s.cooldown * 60));
    }

    pub fn supported(s: *const Spec) bool {
        return s.missing.len == 0 and s.effects.len != 0;
    }

    pub fn validate(s: *const Spec, d: *const graph.Definition) !void {
        if (s.cooldown > 1000000 or s.extra > 1000000 or s.pet != null and s.pet.? > 2 or s.effects.len > 512) return error.InvalidAbility;
        if (s.overfill) |p| if (p[0] <= 0) return error.InvalidCooldown;
        for (s.effects) |effect| switch (effect) {
            .attack => |q| {
                if (q.group.len == 0 or q.group.len > 512 or (q.phases.len != 0 and q.phases.len != q.group.len)) return error.InvalidAbilityGroup;
                for (q.group) |w| if (w.attack >= d.setup.attacks.len) return error.InvalidAbilityAttack;
            },
            .blade => |q| try q.validate(d),
            .shift => |q| if (q.attack != model.none and q.attack >= d.setup.attacks.len) return error.InvalidShift,
            .warcry => |q| if (q.attack >= d.setup.attacks.len or q.interval == 0 or q.duration == 0 or q.range <= 0 or q.distance <= 0) return error.InvalidWarcry,
            .syphonMana => |q| if (q.percent < 0 or q.percent > 1) return error.InvalidSyphon,
            .relief => |q| if (q.delay < 0 or q.amount <= 0) return error.InvalidCooldown,
            .transform => |q| if (q.delay == 0 or q.delay > 3600) return error.InvalidHeroForm,
            .barrier => |q| if (s.passive.len == 0 or !q.valid(d.setup.attacks.len)) return error.InvalidBarrier,
            .overcharge => |q| if (q.max == 0 or q.max > 100 or q.step == 0 or q.decay == 0 or q.multiplier <= 0) return error.InvalidOvercharge,
            .eruption => |q| if (q.duration == 0 or q.life <= 0) return error.InvalidEruption,
            .metamorphosis => |q| if (q.cost == 0) return error.InvalidMagus,
            .rebirth => |q| if (q.cost == 0 or q.limit > 1000 or q.duration == 0 or q.zombie >= d.setup.attacks.len or q.explosion >= d.setup.attacks.len) return error.InvalidMagus,
            .spikeageddon => |q| if (!q.valid(d.setup.attacks.len)) return error.InvalidSpikeageddon,
            .eclipse => |q| if (q.duration == 0 or q.radius <= 0 or q.scale < 0 or q.scale > 1) return error.InvalidEclipse,
            .carpet => |q| if (!q.valid(d.setup.attacks.len)) return error.InvalidCarpetBomb,
            .primordial => |q| if (!q.valid()) return error.InvalidPrimordialWrath,
            .overclock => |q| if (q.rate <= 0 or q.duration == 0 or (q.paragon > 0 and (q.radius <= 0 or q.zone == 0))) return error.InvalidOverclock,
            .sequence => |*q| try q.validate(d),
            .finalStrike => |q| if (q.attack >= d.setup.attacks.len or q.delay == 0 or q.interval == 0) return error.InvalidFinalStrike,
            .pulse => |q| if (q >= d.setup.attacks.len) return error.InvalidFrost,
            .cascade => |q| if (q.attack >= d.setup.attacks.len or q.speed <= 0 or q.limit == 0 or q.limit > graph.max_towers) return error.InvalidFrost,
            .burial => |q| if (q.attack >= d.setup.attacks.len or q.delay > 36000 or q.period > 36000) return error.InvalidFrost,
            .frostbite => |q| if (q.duration == 0 or q.damage < 0 or q.damage > 1000000) return error.InvalidFrost,
            .missile => |q| if (q >= d.setup.attacks.len or d.setup.attacks[q].missile == null) return error.InvalidMissile,
            .flight => |q| if (q.speed <= 0 or q.duration == 0) return error.InvalidAbility,
            .swarm => |*q| try q.validate(d, true),
            .mine => |q| if (q.radius < 0 or q.attack >= d.setup.attacks.len or q.surfaces.len != d.setup.terrain.areas.len) return error.InvalidMine,
            .blast => |q| if (q.duration == 0 or q.speed <= 0 or q.multiplier <= 0 or q.multiplier > 1) return error.InvalidBlast,
            .barrage => |q| try q.validate(d.setup.attacks.len),
            .biohack => |q| if (q.duration == 0 or q.count == 0 or q.count > graph.max_towers or q.shutoff > 3600) return error.InvalidBiohack,
            .syphon => |q| if (q.duration == 0 or q.multiplier < 1) return error.InvalidSyphon,
            .light => |q| if (q.duration == 0 or q.scale <= 0 or q.radius <= 0) return error.InvalidLight,
            .sacrifice => |q| if (q.step <= 0 or q.xp < 0 or q.duration == 0 or q.cap > 100000 or q.rate + q.extra(q.cap) >= 1) return error.InvalidSacrifice,
            .shells => |q| if (q.duration == 0 or q.count > 100) return error.InvalidShells,
            .pointer => |q| if (q.duration == 0 or q.accuracy < 0 or q.accuracy > 1) return error.InvalidPointer,
            .summon => |*unit| {
                try unit.validate(d);
                if (unit.duration == 0) return error.InvalidLifespan;
            },
            .grapple => |q| try q.validate(d.setup.attacks.len),
            .rupture => |q| if (q.interval == 0 or q.attack >= d.setup.attacks.len) return error.InvalidForest,
            .drops => |items| {
                if (items.len == 0 or items.len > 8) return error.InvalidDrop;
                for (items) |item| if (item.release == 0 or item.release > 36000 or item.pickup.duration > 36000 or item.amount < 0) return error.InvalidDrop;
            },
            .singleOut => |q| if (q.minimum > q.maximum or q.damage == 0 or q.attack >= d.setup.attacks.len) return error.InvalidSingleOut,
            .ammo => |q| if ((q.shots == 0 and q.duration == 0) or q.limit == 0 or q.life <= 0 or q.damage < 0 or (q.maim != @import("../catalog/model.zig").none and q.maim >= d.setup.effects.len)) return error.InvalidAmmo,
            .zap => |q| if (q.attack >= d.setup.attacks.len or q.interval == 0) return error.InvalidLightning,
            .damageAll => |q| if (q.attack >= d.setup.attacks.len) return error.InvalidPulse,
            .immunity => |q| if (q.allowed.len != d.info.len) return error.InvalidImmunity,
            .morph => |q| {
                if (q.weapons.len == 0 or q.targets.len == 0) return error.InvalidMorph;
                for (q.weapons) |w| if (w.attack >= d.setup.attacks.len) return error.InvalidMorph;
            },
            .arms => |q| if (q.factor <= 0) return error.InvalidArms,
            .zone => |q| if (q.tiers.len > 3 or (q.buff.kind == .damageModifier and q.buff.modifier == null) or (q.buff.kind == .ricochet and q.buff.bounce == null)) return error.InvalidZone,
            .club => |q| if (q.count == 0 or q.rate <= 0) return error.InvalidClub,
            else => {},
        };
    }
};

pub const Captured = struct {
    id: i64,
    tower: i64,
    name: []const u8,
    active: bool,
    remaining: f32,
    cooldown: f32,
    charges: u32,
};

pub const Weapon = struct {
    attack: u32,
    mode: model.Target,
    auto: bool,
    unconditional: bool = false,
    mainRotation: bool,
    spin: f32,
    starting: u32,
};
pub const Attack = struct {
    duration: u32,
    once: bool,
    processNow: bool,
    require: bool,
    replace: bool,
    roundEnd: bool,
    group: []const Weapon,
    phases: []const u32 = &.{},
};

pub const Club = struct {
    duration: u32,
    maxTier: u32,
    count: u32,
    reach: f32,
    rate: f32,
    radius: f32,
    pierce: f32,
    damage: f32,
    immune: u32,
    eject: [3]f32,
};
pub const Turbo = struct { duration: u32, rate: f32, damage: f32, radius: f32, block: bool, camo: bool = false };
pub const Bounty = struct {
    bad: f32 = 0,
    boss: f32 = 0,
    trees: bool = false,
    towers: u64,
    tiers: [6]f32,
    base: f32,
    range: f32,
    cap: f32,

    // CashPerTowerInRange.CanUseAbility (1155bd0) checks configured
    // amounts, independently of which towers are currently in range.
    pub fn canUse(self: *const Bounty) bool {
        for (self.tiers) |value| if (value != 0) return true;
        return self.base != 0;
    }
};
pub const Morph = struct {
    duration: u32,
    limit: u32,
    maxTier: u32,
    maxCost: f32,
    towers: u64,
    allowUpgrade: bool,
    excluded: bool,
    weapons: []const graph.Weapon,
    range: f32,
    targets: []const model.Target,
    camo: bool,
};
pub const Overclock = struct { duration: u32, rate: f32, village: f32, tiers: [6]f32, paragon: f32 = 0, radius: f32 = 0, zone: u32 = 0 };
pub const Effect = union(enum) {
    attack: Attack,
    transform: struct { delay: u32 },
    barrier: @import("../bloons/leak.zig").Barrier,
    overcharge: struct { max: u32, step: u32, decay: u32, multiplier: f32 },
    eruption: struct { duration: u32, life: f32 },
    metamorphosis: struct { cost: u32 },
    rebirth: @import("../towers/magus.zig").Rebirth,
    spikeageddon: @import("../towers/abilities/spikeageddon.zig").Spec,
    eclipse: struct { duration: u32, radius: f32, scale: f32, include: u64, exclude: u64 },
    carpet: @import("../towers/air/carpet.zig").Spec,
    primordial: @import("../towers/primordial.zig").Spec,
    sequence: @import("../towers/engineer.zig").Sequence,
    finalStrike: @import("../towers/abilities/final_strike.zig").Spec,
    pulse: u32,
    cascade: @import("../towers/frost.zig").Cascade,
    burial: @import("../towers/frost.zig").Burial,
    frostbite: struct { duration: u32, damage: f32, immune: u32 },
    missile: u32,
    flight: struct { duration: u32, speed: f32 },
    swarm: @import("../towers/air/drones.zig").Fleet,
    mine: @import("../towers/mines.zig").Placement,
    blast: @import("../towers/mines.zig").Chain,
    blade: @import("../towers/abilities/blades.zig").Spec,
    shells: @import("../towers/abilities/barrage.zig").Shells,
    explosion: struct { duration: u32, damage: u32 },
    barrage: @import("../towers/abilities/barrage.zig").Spec,
    biohack: @import("../towers/heroes/benjamin.zig").Biohack,
    syphon: @import("../towers/heroes/benjamin.zig").Syphon,
    light: @import("../towers/heroes/adora.zig").Light,
    sacrifice: @import("../towers/heroes/adora.zig").Sacrifice,
    pointer: struct { towers: u64, accuracy: f32, duration: u32 },
    artillery: struct { towers: u64, duration: u32 },
    summon: @import("../towers/subtower.zig").Spec,
    grapple: @import("../towers/grapple.zig").Spec,
    drops: []const @import("../economy/resupply.zig").Drop,
    singleOut: @import("../towers/sniper.zig").Config,
    ammo: @import("../economy/resupply.zig").Ammo,
    zap: @import("../towers/sky.zig").Zap,
    damageAll: ability.Pulse,
    immunity: struct { duration: u32, allowed: []const bool },
    totem: struct { duration: u32 },
    pause: struct { duration: u32, excludeAbilities: bool },
    turbo: Turbo,
    shift: struct { duration: u32, local: bool, attack: u32 = model.none },
    battlecry: void,
    syphonMana: struct { percent: f32 },
    resist: struct { duration: u32, names: []const []const u8 },
    warcry: @import("../towers/heroes/warcry.zig").Spec,
    relief: ability.Relief,
    redeploy: struct { duration: u32 = 0 },
    scrapCash: void,
    lives: struct { amount: f32 },
    bounty: Bounty,
    loan: struct { amount: f32, rate: f32 },
    arms: struct { duration: u32, factor: f32, local: bool, name: []const u8 },
    increaseRange: struct { duration: u32, factor: f32, add: f32 },
    takeAim: struct { duration: u32, factor: f32, spread: f32, remove: u32 },
    bombBuff: struct { duration: u32, damage: f32 },
    overclock: Overclock,
    ultra: struct { rate: f32, village: f32, limit: u32 },
    club: Club,
    morph: Morph,
    zone: struct {
        duration: u32,
        name: []const u8,
        base: u64,
        tiers: []const [2]u32,
        local: bool = false,
        follow: bool = false,
        own: bool = true,
        water: bool = false,
        normal: bool = false,
        buff: struct { bounce: ?@import("../combat/flight.zig").Bounce = null, kind: @import("../towers/variants.zig").Kind, value: f32, modifier: ?model.Modifier = null },
    },
    doorGunner: void,
    deployCargo: void,
    emergency: struct { duration: u32, swivel: f32 },
    comortarated: void,
    rupture: @import("../towers/forest.zig").Rupture,
    tech: void,
};
