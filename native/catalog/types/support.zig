const std = @import("std");
pub const max_groups = 64;
const none = model.none;
const variants = @import("variants.zig");
const model = @import("../model.zig");

// IgnoreAllMutatorsTower.FilterMutation (105db90) returns permission.
// Only these IDs can pass. Classify them before discarding mutator names.
pub const Mutation = enum {
    ordinary,
    allowed,
    debuff,

    pub fn classify(name: []const u8) Mutation {
        const eql = std.mem.eql;
        if (eql(u8, name, "DisplayModel_FreezeWater") or eql(u8, name, "BottleHotSauce")) return .allowed;
        if (eql(u8, name, "TowerStun") or eql(u8, name, "TowerFreeze") or eql(u8, name, "MagmaDebuff")) return .debuff;
        return .ordinary;
    }

    pub fn permits(id: Mutation, base: []const u8) bool {
        if (id != .debuff) return id == .allowed;
        for ([_][]const u8{ "BuccaneerLesserPlane", "SentryParagonRed", "SentryParagonBlue", "SentryParagonGreen", "SentryParagonChild", "BuccaneerParagonPlane", "AmbushBot" }) |key| {
            if (std.mem.eql(u8, base, key)) return true;
        }
        return false;
    }
};

pub const Buff = struct {
    group: u8,
    kind: variants.Kind,
    value: f32,
    additive: f32 = 0,
    stacks: u32 = 0,
    priority: i32 = 0,
    unique: bool = true,
    mutation: Mutation = .ordinary,
    bases: u64 = ~@as(u64, 0),
    sets: []const u32 = &.{},
    radius: ?f32 = null,
    own: bool,
    paragon: bool = false,
    everywhere: bool,
    totem: bool = false,
    requires_totem: bool = false,
    water: bool = false,
    highest: ?[2]u32 = null,
    tiers: ?[3][2]u32 = null,
    modifier: ?model.Modifier = null,
    damage: f32 = 0,
    pierce: f32 = 0,
};

pub const Zone = struct {
    group: u8,
    radius: f32,
    bind: bool,
    offset: f32,
    include: u64,
    exclude: u64,
    invisible: bool,
    scale: f32,
    grow: bool,
    follow: bool = false,
};

pub const Discount = struct {
    group: u8,
    amount: f32,
    limit: u32,
    low: u32,
    high: u32,
    own: bool,
    everywhere: bool,
    targets: u64 = ~@as(u64, 0),
};

pub const Stack = struct {
    group: u8,
    targets: u64,
    tiers: [3][2]u32,
    limit: u32,
    multiplier: f32,
};

pub const Allies = struct {
    kind: enum { shinobi, poplust },
    targets: u64,
    limit: u32,
    rate: f32,
    pierce: f32 = 0,
};

pub const Link = struct { slot: u32, paired: bool, offset: f32 };

pub const Opening = struct { factor: f32, duration: u32 };

pub const Submerge = struct { globalScale: f32, local: f32, xp: f32, paragon: f32 = 0 };

pub const Nautical = struct { damage: f32, pierce: f32, heroDamage: f32, heroPierce: f32, heroRate: f32, heroXp: f32 };

pub const Obyn = struct { trees: f32, cooldown: f32, radius: f32, rate: f32, damage: f32, brambles: f32 };

pub const Absorb = struct { shop: u32, path: u32, amount: f32 };

pub const Opolis = struct { shop: u32, threshold: u32, base: f32, value: f32, count: u32 };

pub const City = struct { shop: u32, after: u32, periodic: bool = false };

pub const Resistance = struct {
    mask: u32,
    chance: f32,
};

pub const Config = struct {
    aim_totem: bool = false,
    resistance: ?Resistance = null,
    category: u32 = 0,
    buffs: []const Buff = &.{},
    zones: []const Zone = &.{},
    discounts: []const Discount = &.{},
    winter: ?@import("weapons.zig").Frost.Winter = null,
    workshop: ?@import("aircraft.zig").Jet.Workshop = null,
    stack: ?Stack = null,
    allies: ?Allies = null,
    ice: f32 = 0,
    pool: f32 = 0,
    height: f32 = 0,
    water: f32 = 1,
    amphibious: bool = false,
    water_height: f32 = 0,
    cash: f32 = 0,
    links: []const Link = &.{},
    opening: ?Opening = null,
    submerge: ?Submerge = null,
    nautical: ?Nautical = null,
    obyn: ?Obyn = null,
    absorb: ?Absorb = null,
    opolis: ?Opolis = null,
    city: ?City = null,
    zombies: ?[2]f32 = null,
    grave: bool = false,
    detect_camo: bool = false,

    pub fn validate(c: *const Config, count: usize) !void {
        if (c.resistance) |q| if (q.chance < 0 or q.chance > 1) return error.InvalidChance;
        for (c.buffs) |b| if (b.group >= max_groups or b.kind == .damageModifier and b.modifier == null) return error.InvalidSupport;
        for (c.zones) |z| if (z.group >= max_groups or z.radius < 0) return error.InvalidZone;
        for (c.discounts) |d| if (d.group >= max_groups) return error.InvalidDiscount;
        if (c.workshop) |w| if (w.stacks) |s| if (s.threshold <= 0 or w.speed < 0 or s.rate < 0) return error.InvalidWorkshop;
        if (c.stack) |s| if (s.group >= max_groups or s.multiplier <= -1) return error.InvalidSupport;
        if (c.absorb) |v| if (v.shop != none and v.shop >= count or v.path >= 3) return error.InvalidAbsorption;
        if (c.opolis) |v| if (v.threshold == 0 or v.count == 0) return error.InvalidAbsorption;
        if (c.opening) |v| if (v.factor <= 0) return error.InvalidSupport;
        if (c.city) |v| if (v.shop != none and v.shop >= count) return error.InvalidCity;
    }
};
