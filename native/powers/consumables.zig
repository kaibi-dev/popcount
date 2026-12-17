//! Timed item effects belong to the recipient. Upgrades keep the remaining
//! rounds and the version purchased, even after the shopkeeper levels up.
const std = @import("std");
const model = @import("../catalog/model.zig");
const variants = @import("../towers/variants.zig");
const graph = @import("../catalog/catalog.zig");
const Kind = @import("items.zig").Kind;
const Shop = @import("items.zig").Shop;

const Effect = struct {
    level: u32 = 0,
    rounds: u32 = 0,

    fn apply(self: *Effect, version: u32, duration: u32) !void {
        if (self.level >= version or duration == 0) return error.ItemAlreadyActive;
        self.* = .{ .level = version, .rounds = duration };
    }
    fn advance(self: *Effect) bool {
        if (self.rounds == 0) return false;
        self.rounds -= 1;
        if (self.rounds > 0) return false;
        self.level = 0;
        return true;
    }
};

fn eligible(attacks: []const model.Attack, id: u32, kind: Kind, sharp: u32, depth: u32) bool {
    if (depth >= 16 or id >= attacks.len) return false;
    const a = &attacks[id];
    const applies = switch (kind) {
        .JarOfPickles => a.damage > 0,
        .SharpeningStone => a.damage > 0 and a.immune == sharp,
        .SeeInvisibilityPotion => !a.camo or !a.sees_camo,
        else => false,
    };
    if (applies) return true;
    for (a.triggers) |trigger| if (eligible(attacks, trigger.child, kind, sharp, depth + 1)) return true;
    return false;
}

pub const Buffs = struct {
    stone: Effect = .{},
    pickles: Effect = .{},
    potion: Effect = .{},
    fertilizer: Effect = .{},

    pub fn give(self: *Buffs, d: *const graph.Definition, weapons: []const graph.Weapon, kind: Kind, level: u32) !void {
        const s = &d.geraldo.?;
        if (kind != .Fertilizer) {
            for (weapons) |w| {
                if (eligible(d.setup.attacks, w.attack, kind, s.stone.sharpProperty, 0)) break;
            } else return error.InvalidItemTarget;
        }
        switch (kind) {
            .SharpeningStone => try self.stone.apply(if (level >= s.stone.bonusPierceAtLevel) 2 else 1, s.stone.rounds),
            .JarOfPickles => try self.pickles.apply(if (level >= s.pickles.bonusFortDamageAtV2) 3 else if (level >= s.pickles.bonusFortDamageAt) 2 else 1, s.pickles.rounds),
            .SeeInvisibilityPotion => {
                const upgraded = level >= s.potion.upgradeV2At;
                try self.potion.apply(if (level >= s.potion.upgradeV3At) 3 else if (upgraded) 2 else 1, if (upgraded) s.potion.roundsUpgradedTo else s.potion.rounds);
            },
            .Fertilizer => try self.fertilizer.apply(1, s.fertilizer.rounds),
            else => return error.InvalidItemTarget,
        }
    }

    pub fn finish(self: *Buffs) bool {
        var changed = false;
        inline for (.{ "stone", "pickles", "potion", "fertilizer" }) |key| changed = @field(self, key).advance() or changed;
        return changed;
    }
    pub fn range(self: *const Buffs, s: *const Shop) f32 {
        return if (self.potion.level >= 2) s.potion.upgradedRangeScale else 1;
    }
    pub fn apply(self: *const Buffs, s: *const Shop, e: *variants.Effects) !void {
        if (self.stone.level != 0) try e.append(.{ .kind = .sharpeningStone, .value = s.stone.pierceIncrease + if (self.stone.level == 2) s.stone.bonusPierce else 0, .additive = @floatFromInt(s.stone.sharpProperty) });
        if (self.pickles.level != 0) {
            try e.add(.rateDivisor, s.pickles.attackSpeedScale);
            try e.add(.damage, s.pickles.damageIncrease);
            if (self.pickles.level >= 2) {
                const mod = &s.fort[self.pickles.level - 2];
                if (mod.add != 0) try e.append(.{ .kind = .damageModifier, .modifier = mod, .value = 0 });
            }
        }
        if (self.potion.level != 0) {
            try e.add(.visibility, 1);
            if (self.potion.level >= 2) try e.add(.rangeScale, self.range(s));
            if (self.potion.level >= 3) try e.append(.{ .kind = .damageModifier, .modifier = &s.camo, .value = 0 });
        }
    }
};
