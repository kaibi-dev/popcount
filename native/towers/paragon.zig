//! The tier-six action has its own offer and investment calculation.
//! TowerModel.paragonUpgrade is not an edge on a regular upgrade path.
const std = @import("std");
const graph = @import("../catalog/catalog.zig");
const model = @import("../catalog/model.zig");
const sim = @import("../sim/match.zig");
const Match = sim.Match;
const Tower = sim.Tower;
const none = model.none;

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

pub const Investment = struct {
    damage: f32 = 0,
    cash: f32 = 0,
    tiers: f32 = 0,
    fifths: f32 = 0,
    bonus: f32 = 0,
    total: f32 = 0,
    degree: u32 = 1,
    sacrificed: u32 = 0,
    paid: u32 = 0,

    // GetTowerInvestment (10820b0), CombineInvestments (1080290).
    fn include(v: *Investment, r: *const Rules, t: *const Tower, cost: f32, index: u32) void {
        const hits: f32 = @floatFromInt(t.damage);
        const earned: f32 = @floatCast(t.earned);
        const amount = hits / r.popsOverX + (r.cashEarnedContributionModifier * earned) / r.popsOverX;
        v.damage = @min(r.maxPowerFromPops, v.damage + amount);
        if (t.tier() < 5) {
            const tiers: f32 = @floatFromInt(t.tiers[0] + t.tiers[1] + t.tiers[2]);
            v.tiers = @min(r.maxPowerFromNonTier5Count, v.tiers + tiers * r.nonTier5TowersMultByX);
            v.cash = @min(r.maxPowerFromMoneySpent, v.cash + t.worth / (cost / r.moneySpentOverX));
        } else if (index > 2) v.fifths = @min(r.maxPowerFromTier5Count, v.fifths + r.tier5TowersMultByX);
        v.total = v.cash + v.damage + v.tiers + v.fifths + v.bonus;
    }

    fn invest(v: *Investment, r: *const Rules, cost: f32, paid: u32) void {
        // StartSacrifice (1085370) applies the player contribution in
        // double precision, then converts to a float before rounding up.
        const units = @as(f64, @floatFromInt(paid)) / (@as(f64, cost) / r.moneySpentOverX);
        const extra = @ceil(@as(f32, @floatCast(units / (1 + @as(f64, r.paidContributionPenalty)))));
        const amount = @min(r.maxPowerFromMoneySpent, v.cash + extra);
        v.total += amount - v.cash;
        v.cash = amount;
        v.paid = paid;
        v.degree = r.degree(v.total);
    }
};

pub const State = struct {
    rounds: u32 = 0,
    value: Investment,
    ready: u32,
    scale: Bonus,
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

pub fn offer(m: *const Match, t: *const Tower) ?Offer {
    const q = m.data().shop[t.shop].paragon orelse return null;
    if (t.tier() != 5 or t.lifted or t.morph != null or !q.from(t.profile)) return null;
    var paths: [3]bool = @splat(false);
    for (m.towers.items) |*other| {
        if (t.shop != other.shop) continue;
        if (other.paragon != null or other.lifted) return null;
        for (other.tiers, 0..) |n, i| if (n == 5) {
            paths[i] = true;
        };
    }
    return if (paths[0] and paths[1] and paths[2]) q else null;
}

pub fn predict(m: *const Match, t: *const Tower, q: Offer, paid: u32) Investment {
    const r = &m.data().degrees.?;
    var value: Investment = .{};
    var fifths: u32 = 0;
    for (m.towers.items) |*other| {
        if (other.shop != t.shop or other.tier() < 5) continue;
        value.include(r, other, q.cost, fifths);
        fifths += 1;
        if (other.id != t.id) value.sacrificed += 1;
    }
    for (m.towers.items) |*other| {
        if (other.shop != t.shop or other.tier() >= 5) continue;
        value.include(r, other, q.cost, fifths);
        value.sacrificed += 1;
    }
    for (m.geraldo.units.items) |u| if (u.version.power > 0) {
        value.bonus += u.version.power;
        value.total += u.version.power;
        value.sacrificed += 1;
    };
    value.invest(r, q.cost, paid);
    return value;
}

pub fn purchase(m: *Match, t: *Tower, paid: u32) !void {
    const q = offer(m, t) orelse return error.ParagonUnavailable;
    const cost = @as(f64, q.cost) + @as(f64, @floatFromInt(paid));
    if (cost > m.cash) return error.InsufficientCash;
    const result = predict(m, t, q, paid);
    const id = t.id;
    const family = t.shop;
    const delay = m.data().profiles[q.next].paragon_delay.?;
    m.abilities.remove(id);
    t.items = .{};
    t.forest = null;
    t.tiers = .{ 6, 0, 0 };
    t.paragon = .{ .value = result, .ready = m.tick +| delay, .scale = m.data().degrees.?.bonus(result.degree) };
    try m.configure(t, q.next, false);
    t.worth += @floatCast(cost);
    t.ready = @max(t.ready, t.paragon.?.ready);
    try m.abilities.bind(m, t, &.{});
    m.cash -= cost;
    var i = m.towers.items.len;
    while (i > 0) {
        i -= 1;
        const other = &m.towers.items[i];
        if (other.shop == family and other.id != id) m.remove(other.id, false);
    }
    i = m.geraldo.units.items.len;
    while (i > 0) {
        i -= 1;
        if (m.geraldo.units.items[i].version.power == 0) continue;
        const used = m.geraldo.units.orderedRemove(i);
        m.geraldo.remove(used.id);
    }
    m.refresh();
}

// Immediate effects bypass the persistent weapon list. Derive their
// projectile trees with the same degree as the emitting tower, then update
// the world's view in case deriving children reallocated the variant bank.
pub fn payload(m: *Match, t: *const Tower, id: u32) !u32 {
    const p = t.paragon orelse return id;
    const variant = try m.bank.derive(m.storage.allocator(), m.data().setup.attacks, id, .{ .weapon = false }, &.{
        .{ .kind = .paragon, .value = @floatFromInt(p.value.degree), .degrees = &m.data().degrees.? },
    });
    m.world.?.variants = m.bank.values.items;
    return variant;
}
