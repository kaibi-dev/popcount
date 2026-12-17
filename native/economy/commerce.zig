//! Merchant income, trade support and stacked resale modifiers.
const std = @import("std");
const sim = @import("../sim/match.zig");
const model = @import("../catalog/model.zig");
const variants = @import("../towers/variants.zig");
const within = @import("../towers/support.zig").within;

pub const Cashback = struct {
    group: u8,
    targets: u64,
    value: f32,
    limit: u32,
    cap: f32,
};

pub const Empire = struct {
    limit: u32,
    merchant: f32,
    favoured: f32,
    damage: f32,
    modifiers: [2]model.Modifier,
};

pub const Config = struct {
    sell: f32 = 0,
    cashback: ?Cashback = null,
    additional: ?Cashback = null,
    merchant: bool = false,
    empire: ?Empire = null,
    market: ?struct { multiplier: f32, limit: u32 } = null,
    flagship: f32 = 1,
    naval_paragon: f32 = 1,
    naval: enum { none, always, water } = .none,
};

pub const State = struct {
    resale: f32 = 0,
    cap: f32 = 0.95,
    empire: u32 = model.none,
    rate: f32 = 1,
    cash: f32 = 0,

    pub fn effects(self: State, m: *const sim.Match, out: *variants.Effects) !void {
        if (self.rate != 1) try out.add(.rate, self.rate);
        if (self.empire == model.none) return;
        const trade = &m.data().profiles[self.empire].commerce.empire.?;
        try out.add(.damage, trade.damage);
        for (&trade.modifiers) |*q| try out.append(.{ .kind = .damageModifier, .value = 1, .modifier = q });
    }
};

pub fn resolve(m: *sim.Match) void {
    var empires: u32 = 0;
    var source: u32 = model.none;
    var rate: f32 = 1;
    var has_cashback = false;
    var count: [2]u32 = @splat(0);
    for (m.towers.items) |*t| {
        const p = m.profile(t);
        const cfg = &p.commerce;
        t.trade = .{ .resale = cfg.sell, .cash = p.round_cash };
        if (cfg.empire != null) {
            empires += 1;
            source = t.profile;
        }
        if (cfg.merchant and (t.tiers[2] == 3 or t.tiers[2] == 4)) count[t.tiers[2] - 3] += 1;
        has_cashback = has_cashback or cfg.cashback != null;
        rate = @min(rate, cfg.flagship);
    }
    // TradeEmpireBuff.UpdateMutators (10e5f60) ranks tier four ships ahead
    // of tier three, then takes cap * active empires. The empire is not a merchant.
    var capacity: u32 = 0;
    var bonus: f32 = 0;
    if (source != model.none) {
        const spec = &m.data().profiles[source].commerce.empire.?;
        capacity = spec.limit *| empires;
        const favoured = @min(capacity, count[1]);
        const merchants = @min(capacity - favoured, count[0]);
        bonus = @as(f32, @floatFromInt(favoured)) * spec.favoured + @as(f32, @floatFromInt(merchants)) * spec.merchant;
    }
    if (capacity > 0) {
        for ([_]u32{ 4, 3 }) |tier| {
            for (m.towers.items) |*t| {
                if (capacity == 0) break;
                if (t.tiers[2] != tier or !m.profile(t).commerce.merchant) continue;
                t.trade.empire = source;
                t.trade.cash += bonus;
                capacity -= 1;
            }
        }
    }
    for (m.towers.items) |*t| {
        const p = m.profile(t);
        const cfg = &p.commerce;
        if (cfg.naval == .always or (cfg.naval == .water and t.terrain.water)) {
            if (t.paragon != null) {
                for (m.towers.items) |*other| {
                    if (other.id != t.id) t.trade.rate = @min(t.trade.rate, m.profile(other).commerce.naval_paragon);
                }
            } else t.trade.rate = rate;
        }
        if (!has_cashback and !cfg.merchant and cfg.empire == null) continue;
        var stacks: [64]u32 = @splat(0);
        var markets: u32 = 0;
        for (m.towers.items) |*other| {
            const q = &m.profile(other).commerce;
            // CentralMarketMutator.Mutate (1032760) uses the unmodified profile
            // as the basis for each contribution, even with Trade Empire.
            if (cfg.merchant or cfg.empire != null) if (q.market) |market| {
                if (markets < market.limit) {
                    t.trade.cash += (market.multiplier - 1) * p.round_cash;
                    markets += 1;
                }
            };
            // TowerManager.TransformSellAmount (e258f0) includes the source
            // itself, groups by name and checks squared range before stacking.
            for ([_]?Cashback{ q.cashback, q.additional }) |maybe| {
                const c = maybe orelse continue;
                if (c.targets & (@as(u64, 1) << @intCast(t.shop)) == 0) continue;
                if (c.limit > 0 and stacks[c.group] >= c.limit) continue;
                if (!within(other.pos, t.pos, other.range)) continue;
                stacks[c.group] += 1;
                t.trade.resale += c.value;
                t.trade.cap = @min(t.trade.cap, c.cap);
            }
        }
    }
}
