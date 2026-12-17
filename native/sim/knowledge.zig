//! Knowledge whose predicates depend on the current team or target priority.
//! The immutable rules live in the catalog. Refresh the grouped counts only
//! after changes to the team, never per projectile or per simulation tick.
const std = @import("std");
const sim = @import("match.zig");
const Match = sim.Match;
const Tower = sim.Tower;
const Effects = @import("../towers/variants.zig").Effects;

pub const Spec = struct {
    primary_rate: f32 = 1,
    primary_discount: f32 = 0,
    paragon_rate: f32 = 1,
    unique_bonus: f32 = 0,
    unique_cap: u32 = 0,
    bird: ?Bird = null,
    mortar_rate: f32 = 0,
    mortar_pierce: f32 = 0,
    ninja_tier: u32 = 0,
    ninja_count: u32 = 0,
    coral: [6]f32 = @splat(0),
    splash: f32 = 0,
    splash_limit: u32 = 0,
    splash_tier: u32 = 0,
    ocean_discount: f32 = 0,
    ocean_freeze: f32 = 0,
    ocean_limit: u32 = 0,
    raptor_rate: f32 = 0,
    raptor_max: u32 = 0,

    pub const Bird = struct {
        tower: []const u8,
        path: u32,
        tier: u32,
        discount: f32,
        charges: u32,

        pub fn applies(b: Bird, m: *const Match, t: *const Tower, path: u32) bool {
            return m.team.birds_used < b.charges and b.path == path and t.tiers[path] + 1 == b.tier and is(m, t, b.tower);
        }
    };
};

fn is(m: *const Match, t: *const Tower, name: []const u8) bool {
    return std.mem.eql(u8, m.data().shop[t.shop].name, name);
}

fn bit(t: *const Tower) u64 {
    return @as(u64, 1) << @intCast(t.shop);
}

fn primary(m: *const Match, t: *const Tower) bool {
    return m.profile(t).support.category & 1 != 0;
}

fn raptor(m: *const Match, t: *const Tower) ?u32 {
    const h = t.handler orelse return null;
    const pet = h.pets[1] orelse return null;
    const spec = m.profile(t).handler.?.spec(1) orelse return null;
    if (pet.parent != null or spec.power != pet.power) return null;
    return spec.tier;
}

pub const Team = struct {
    birds_used: u32 = 0,
    primary_rate: bool = true,
    primary_discount: bool = true,
    tier_five: u64 = 0,
    unique: u32 = 0,
    nonheroes: u32 = 0,
    ninja: ?i64 = null,
    mermonkeys: u32 = 0,
    splash: u32 = 0,
    raptors: u32 = 0,

    pub fn refresh(team: *Team, m: *const Match) void {
        const q = m.data().knowledge orelse return;
        team.* = .{ .birds_used = team.birds_used };
        var shops: u64 = 0;
        var duplicate = false;
        var highest: u32 = 0;
        var raptor_tier: u32 = 0;
        var mixed = false;
        for (m.towers.items) |*t| {
            const p = m.profile(t);
            if (p.hero == null) team.nonheroes += 1;
            if (m.data().shop[t.shop].category == 64) continue;
            // ComeOnEverybody.CheckBuffs (12480b0) uses the highest tier
            // achieved on each primary tower, including crosspaths.
            const tier = t.tier();
            if (primary(m, t)) {
                if (tier >= 3 or t.paragon != null) team.primary_rate = false;
                if ((tier != 3 and tier != 4) or t.paragon != null) team.primary_discount = false;
            }
            const mask = bit(t);
            if (t.paragon == null and tier == 5) team.tier_five |= mask;
            if (shops & mask != 0) duplicate = true;
            shops |= mask;
            if (q.ninja_count > 0 and is(m, t, "NinjaMonkey")) {
                const level = if (t.paragon != null) 6 else t.tiers[0];
                if (level >= q.ninja_tier and level > highest) {
                    team.ninja = t.id;
                    highest = level;
                }
            }
            if (is(m, t, "Mermonkey")) {
                team.mermonkeys += 1;
                if (t.tiers[2] >= q.splash_tier) team.splash += 1;
            }
            if (q.raptor_max != 0) if (raptor(m, t)) |level| {
                if (raptor_tier != 0 and raptor_tier != level) mixed = true;
                raptor_tier = level;
                team.raptors += 1;
            };
        }
        if (mixed) team.raptors = 0;
        if (!duplicate) team.unique = @min(@as(u32, @popCount(shops)), q.unique_cap);
    }

    pub fn discount(team: Team, m: *const Match, t: *const Tower) f32 {
        const q = m.data().knowledge orelse return 0;
        if (team.primary_discount and primary(m, t)) return q.primary_discount;
        if (team.mermonkeys <= q.ocean_limit and is(m, t, "Mermonkey")) return q.ocean_discount;
        return 0;
    }

    pub fn additive(team: Team, m: *const Match, t: *const Tower, path: u32) f32 {
        _ = team;
        const q = m.data().knowledge orelse return 0;
        const bird = q.bird orelse return 0;
        return if (bird.applies(m, t, path)) bird.discount else 0;
    }

    pub fn effects(team: Team, m: *const Match, t: *const Tower, out: *Effects) !void {
        const p = m.profile(t);
        if (p.flanking > 0 and t.mode == .Last) try out.add(.brewRate, p.flanking);
        const q = m.data().knowledge orelse return;
        if (team.ninja == t.id) try out.add(.arcCount, @floatFromInt(q.ninja_count));
        if (t.paragon != null) {
            if (team.tier_five & bit(t) == 0 and q.paragon_rate != 1) try out.add(.rate, q.paragon_rate);
            return;
        }
        if (m.data().shop[t.shop].category == 64) return;
        if (team.primary_rate and q.primary_rate != 1 and primary(m, t)) try out.add(.rate, q.primary_rate);
        if (team.unique > 0) try out.add(.rateDivisor, 1 + @as(f32, @floatFromInt(team.unique)) * q.unique_bonus);
        if (q.mortar_rate != 0 and team.nonheroes == 1 and t.tier() == 0 and is(m, t, "MortarMonkey")) {
            try out.add(.brewRate, -q.mortar_rate);
            try out.add(.pierceScale, 1 + q.mortar_pierce);
        }
        if (team.mermonkeys == 0) return;
        if (is(m, t, "Mermonkey")) {
            if (team.mermonkeys <= q.ocean_limit and q.ocean_freeze != 0) try out.add(.freezeScale, 1 + q.ocean_freeze);
            if (team.splash > 0 and q.splash > 0 and t.tiers[2] >= q.splash_tier) try out.append(.{ .kind = .splash, .value = q.splash, .additive = @floatFromInt(@min(team.splash, q.splash_limit)) });
        }
        if (q.coral[3] == 0) return;
        var best: f32 = 0;
        for (m.towers.items) |*source| {
            if (source.id == t.id or source.tiers[0] < 3 or !is(m, source, "Mermonkey")) continue;
            if (!@import("../towers/support.zig").within(t.pos, source.pos, source.range)) continue;
            best = @max(best, q.coral[source.tiers[0]]);
        }
        if (best > 1) try out.add(.pierceFromBase, best - 1);
    }

    pub fn petRate(team: Team, m: *const Match, t: *const Tower, path: u32, out: *Effects) !void {
        if (path != 1 or team.raptors == 0 or raptor(m, t) == null) return;
        const q = m.data().knowledge.?;
        try out.add(.rate, 1 - @as(f32, @floatFromInt(@min(team.raptors, q.raptor_max))) * q.raptor_rate);
    }
};
