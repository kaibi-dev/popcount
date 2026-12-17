//! Immutable shop inventory, indexed by the native item order. Inventory
//! quantities, unlock rounds and individual purchases live in Match.
const std = @import("std");
const graph = @import("../catalog/catalog.zig");
const model = @import("../catalog/model.zig");
const Text = []const u8;

pub const Kind = enum(u32) {
    ShootyTurret,
    StackOfOldNails,
    CreepyIdol,
    JarOfPickles,
    RareQuincyActionFigure,
    SeeInvisibilityPotion,
    TubeOfAmazoGlue,
    SharpeningStone,
    WornHerosCape,
    BladeTrap,
    BottleHotSauce,
    Fertilizer,
    PetRabbit,
    RejuvPotion,
    GenieBottle,
    ParagonPowerTotem,
};
pub const count = @typeInfo(Kind).@"enum".field_names.len;
pub const Wind = struct { range: f32, min: f32, max: f32, chance: f32, period: u32, speed: f32, stun: [3]u32 };
pub const Version = struct {
    level: u32,
    tower: Text = "",
    radius: f32 = 0,
    selectable: bool = false,
    rounds: u32 = 0,
    sell: f32 = 0,
    power: f32 = 0,
    unit: ?@import("../towers/subtower.zig").Spec = null,
    attack: u32 = model.none,
    wind: ?Wind = null,
};
pub const Item = struct {
    name: Kind,
    cost: i32,
    level: u32,
    initial: u32,
    max: u32,
    rounds: u32,
    add: u32,
    unique: bool,
    limit: u32,
    between: bool,
    blocked: Text,
    banned: []const Text,
    rotate: bool = false,
    versions: []const Version,

    pub fn version(q: *const Item, level: u32) ?*const Version {
        for (q.versions, 0..) |*v, i| if (v.level > level) return if (i == 0) null else &q.versions[i - 1];
        return if (q.versions.len == 0) null else &q.versions[q.versions.len - 1];
    }
    pub fn allowed(q: *const Item, mode: Text) bool {
        for (q.banned) |other| if (std.mem.eql(u8, mode, other)) return false;
        return true;
    }
};
pub const Worth = struct {
    rates: [3]f32,
    brackets: [2]u32,
};
pub const Shop = struct {
    items: []const Item,
    surfaces: []const @import("../maps/placement.zig").Surface,
    worth: Worth,
    camo: model.Modifier,
    fort: [2]model.Modifier,
    heal: f32,
    rabbits: u32,
    rabbitRadius: f32,
    rabbitIdle: u32,
    pickles: struct { attackSpeedScale: f32, damageIncrease: f32, rounds: u32, bonusFortDamageAt: u32, bonusFortDamageAtV2: u32, bonusFortDamage: f32, bonusFortDamageV2: f32 },
    potion: struct { rounds: u32, upgradeV2At: u32, roundsUpgradedTo: u32, upgradedRangeScale: f32, upgradeV3At: u32, bonusCamoDamage: f32 },
    stone: struct { pierceIncrease: f32, sharpProperty: u32, bonusPierceAtLevel: u32, bonusPierce: f32, rounds: u32 },
    fertilizer: struct { cashScale: f32, rounds: u32, path1TierLimit: i32, path2TierLimit: i32, path3TierLimit: i32 },
    cape: struct { base: Text, change: Text, tiers: [3]u32, limit: [3]u32 },

    pub fn validate(s: *const Shop, d: *const graph.Definition) !void {
        if (s.items.len != count or s.surfaces.len != d.setup.terrain.areas.len or s.rabbits < 1 or s.rabbits > 256 or s.heal < 0 or s.worth.brackets[1] <= s.worth.brackets[0]) return error.InvalidInventory;
        for (s.items, 0..) |q, i| {
            if (@backingInt(q.name) != i or q.cost < 0 or q.level > 20 or q.initial > q.max or q.max > 1000 or q.rounds == 0 or q.add > q.max) return error.InvalidItem;
            for (q.versions, 0..) |*v, j| {
                if (v.level > 20 or (if (j == 0) v.level != 0 else v.level <= q.versions[j - 1].level) or v.radius < 0 or v.rounds > 1000 or v.attack != model.none and v.attack >= d.setup.attacks.len) return error.InvalidItem;
                if (v.unit) |*u| try u.validate(d);
                if (v.wind) |w| if (w.range < 0 or w.min < 0 or w.max < w.min or w.period == 0 or w.chance < 0 or w.chance > 1) return error.InvalidItem;
                const valid = switch (q.name) {
                    .StackOfOldNails, .BladeTrap, .TubeOfAmazoGlue => v.attack != model.none,
                    .CreepyIdol => v.wind != null,
                    .ShootyTurret, .GenieBottle, .BottleHotSauce, .PetRabbit => v.unit != null,
                    .ParagonPowerTotem, .RareQuincyActionFigure => v.selectable,
                    else => false,
                };
                if (!valid) return error.InvalidItem;
            }
            switch (q.name) {
                .JarOfPickles, .SeeInvisibilityPotion, .SharpeningStone, .WornHerosCape, .Fertilizer, .RejuvPotion => {},
                else => if (q.versions.len == 0) return error.InvalidItem,
            }
        }
    }
};
