//! The tier-six action has its own offer and investment calculation.
//! TowerModel.paragonUpgrade is not an edge on a regular upgrade path.
const std = @import("std");
const Attack = @import("../catalog/model.zig").Attack;
const specs = @import("../catalog/types/paragon.zig");
const sim = @import("../sim/match.zig");
const Match = sim.Match;
const Tower = sim.Tower;
pub const Offer = specs.Offer;
pub const Rules = specs.Rules;
pub const Bonus = specs.Bonus;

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

    pub fn weaponStart(p: *const State, a: *const Attack, pending_flagship: bool) u32 {
        if (a.has(.carrier) and pending_flagship) return 0;
        // AddBehaviorsOrUpdateModels (12735f0) registers newly added secondary,
        // airborne seeker, and orbit attacks after the sacrifice callback.
        if (a.value(.magus) != .any or a.has(.orbit_display) or a.has(.attack_origin) or
            (a.airborne and a.has(.seek)) or
            std.mem.eql(u8, a.attack_name, "AttackModel_FlashBombAttack_") or
            std.mem.eql(u8, a.attack_name, "AttackModel_SabotageAttack_") or
            std.mem.eql(u8, a.attack_name, sticky)) return p.ready +| 1;
        // ParagonTower.Process (10833a0) starts the sacrifice on the first
        // pass after purchase. Weapons run before Finish on the expiry pass.
        return p.ready +| 2;
    }
};

pub const validate = specs.validate;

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
    if (m.world) |*w| if (m.data().profiles[q.next].hooks != null) {
        const Retired = @import("../sim/process.zig").Retired;
        var timers: @import("std").ArrayList(u64) = .empty;
        var pops: @import("std").ArrayList(u64) = .empty;
        for (m.towers.items) |*other| {
            if (other.id != id and other.shop == family) try pops.append(w.alloc, other.pops);
        }
        for (w.cycles, w.data.weapons) |cycle, slot| {
            const plane = cycle.plane orelse continue;
            if (!slot.controller or plane.parent != id or !plane.reset) continue;
            try pops.append(w.alloc, plane.pops);
            try timers.append(w.alloc, w.aircraft[slot.air].pilot.?.timer);
        }
        const retired = try w.alloc.create(@import("../sim/process.zig").RetiredFighters);
        retired.* = .{
            .owner = id,
            .towers = try Retired.init(w.alloc, w.tick, pops.items),
            .pilots = try Retired.init(w.alloc, w.tick, timers.items),
        };
        w.process_list.retired_fighters = retired;
    };
    try m.configure(t, q.next, false);
    // TowerManager.UpgradeTower (e26990) debits the full transaction but
    // adds only upgradeCost to the surviving tower's worth.
    t.worth += q.cost;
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

const sticky = "AttackModel_StickyBombAttack_";

// RotateToTarget.Process (110d630) turns the common display during
// Sticky Bomb's reload. The other attacks read it before their own turn.
pub fn tracks(a: *const Attack) bool {
    return a.filter.moab == true and std.mem.eql(u8, a.attack_name, sticky);
}

test "Ascended Shadow starts secondary attacks before its inherited primary" {
    const p = State{ .ready = 90, .value = .{}, .scale = undefined };
    var a = Attack{ .step = 1, .lifetime = 10, .damage = 1, .pierce = 1, .radius = 1, .period = 10, .reach = 40, .camo = false, .sees_camo = false };
    try std.testing.expectEqual(92, p.weaponStart(&a, false));
    a.attack_name = sticky;
    a.filter.moab = true;
    try std.testing.expectEqual(91, p.weaponStart(&a, false));
    try std.testing.expect(tracks(&a));
    a.attack_name = "AttackModel_FlashBombAttack_";
    try std.testing.expectEqual(91, p.weaponStart(&a, false));
    try std.testing.expect(!tracks(&a));
}
