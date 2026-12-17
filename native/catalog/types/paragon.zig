const model = @import("../model.zig");
const graph = @import("../catalog.zig");
const std = @import("std");

pub const Offer = struct {
    next: u32,
    cost: f32,
    sources: []const u32,

    pub fn from(o: Offer, id: u32) bool {
        return std.mem.findScalar(u32, o.sources, id) != null;
    }
};

pub const Rules = struct {
    thresholds: []const u32,
    attackCooldownReductionX: f32,
    piercePercentPerDegree: f32,
    pierceIncreasePerDegree: f32,
    damagePercentPerDegree: f32,
    damageIncreasePerDegree: f32,
    damageIncreaseForDegrees: f32,
    degreeCount: u32,
    maxPowerFromPops: f32,
    maxPowerFromMoneySpent: f32,
    maxPowerFromNonTier5Count: f32,
    maxPowerFromTier5Count: f32,
    popsOverX: f32,
    moneySpentOverX: f32,
    nonTier5TowersMultByX: f32,
    tier5TowersMultByX: f32,
    bonusBossDamagePercent: f32,
    bonusBossDamagePerDegrees: u32,
    cashEarnedContributionModifier: f32,
    paidContributionPenalty: f32,

    // ParagonTower.UpdateDegreeFromInvestment (10877d0) counts all
    // attained thresholds, including the initial zero-power threshold.
    pub fn degree(r: *const Rules, power: f32) u32 {
        for (r.thresholds, 0..) |limit, i| if (power < @as(f32, @floatFromInt(limit))) return @intCast(i);
        return r.degreeCount;
    }

    // GetDegreeMutator (1080c30) rounds the cooldown percent to tenths
    // and awards an extra step to attack stats at the maximum degree.
    pub fn bonus(r: *const Rules, n: u32) Bonus {
        const progress: f32 = @floatFromInt(n - 1);
        const rate = model.roundEven(@sqrt(progress * r.attackCooldownReductionX) * 10) / 10;
        const last = n >= r.degreeCount;
        return .{
            .interval = 1 / (1 + rate * 0.01),
            .damage = progress * r.damagePercentPerDegree + if (last) r.damagePercentPerDegree else 0,
            .flat = @trunc(progress / r.damageIncreaseForDegrees * r.damageIncreasePerDegree + if (last) r.damageIncreasePerDegree else 0),
            .pierce = progress * r.piercePercentPerDegree + if (last) r.piercePercentPerDegree else 0,
            .extra = progress * r.pierceIncreasePerDegree + if (last) r.pierceIncreasePerDegree else 0,
            .boss = @as(f32, @floatFromInt(n / r.bonusBossDamagePerDegrees)) * r.bonusBossDamagePercent,
        };
    }
};

pub const Bonus = struct {
    interval: f32,
    damage: f32,
    flat: f32,
    pierce: f32,
    extra: f32,
    boss: f32,

    // PowerDegreeMutator.MutateTower (157f700) updates descendant damage
    // and modifier amounts before collision rounding. Pierce truncates the
    // percentage increase, then retains the fractional flat increase.
    pub fn apply(b: Bonus, a: std.mem.Allocator, v: *model.Attack) !void {
        v.pierce += @trunc(v.pierce * b.pierce * 0.01);
        v.pierce += b.extra;
        if (v.damage != 0) {
            const raw: f32 = @floatFromInt(v.damage);
            const amount = @min(2.0e9, raw * b.damage * 0.01 + raw + b.flat);
            v.damage = @intFromFloat(amount);
            v.remainder = amount - @trunc(amount);
        }
        if (v.modifiers.len > 0) {
            const mods = try a.dupe(model.Modifier, v.modifiers);
            for (mods) |*q| {
                q.add = q.add * b.damage * 0.01 + q.add;
            }
            v.modifiers = mods;
        }
    }
};

pub fn validate(d: *const graph.Definition) !void {
    if (d.degrees) |*r| {
        if (r.thresholds.len != r.degreeCount or r.degreeCount == 0 or r.degreeCount > 1000 or r.thresholds[0] != 0 or
            r.popsOverX <= 0 or r.moneySpentOverX <= 0 or r.damageIncreaseForDegrees <= 0 or r.bonusBossDamagePerDegrees == 0 or
            r.paidContributionPenalty < 0 or r.attackCooldownReductionX < 0 or r.damageIncreasePerDegree < 0 or r.damagePercentPerDegree < 0 or
            r.maxPowerFromNonTier5Count < 0 or r.maxPowerFromPops < 0 or r.maxPowerFromMoneySpent < 0 or r.maxPowerFromTier5Count < 0) return error.InvalidDegrees;
        for (r.thresholds[1..], r.thresholds[0 .. r.thresholds.len - 1]) |hi, lo| if (hi <= lo) return error.InvalidDegrees;
    }
    for (d.shop, 0..) |s, i| if (s.paragon) |o| {
        if (d.degrees == null or o.cost <= 0 or o.next >= d.profiles.len or o.sources.len == 0) return error.InvalidParagon;
        const p = &d.profiles[o.next];
        if (p.shop != i or p.paragon_delay == null or p.paragon_delay.? > model.max_frames or p.upgrades.len > 0) return error.InvalidParagon;
        for (o.sources) |src| if (src == o.next or src >= d.profiles.len or d.profiles[src].shop != i) return error.InvalidParagon;
    };
}
