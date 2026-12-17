//! Hero.AddXp, CheckForLevelUp and PurchaseHeroLevelUp. The ordinary tower
//! upgrade graph supplies models, while experience replaces path currency.
const std = @import("std");
const graph = @import("../../catalog/catalog.zig");
const Match = @import("../../sim/match.zig").Match;
const Tower = @import("../../sim/match.zig").Tower;

pub const Spec = struct {
    level: u32,
    scale: f32,
    price: f32,
    next: u32,
    bonus: f32 = 0,
    transforms: []const f32 = &.{},
    levels: u32 = 0,
    form: ?u32 = null,
    masked: bool = false,

    pub fn validate(h: Spec, p: *const graph.Profile, d: *const graph.Definition) !void {
        if (h.level == 0 or h.level > 20 or h.scale < 0 or h.price < 0 or p.upgrades.len > 1) return error.InvalidHero;
        if (h.bonus < 0 or h.levels > 20 - h.level) return error.InvalidHero;
        for (h.transforms) |factor| if (factor < 0 or !std.math.isFinite(factor)) return error.InvalidHero;
        if (h.form) |id| {
            if (id >= d.profiles.len or d.profiles[id].shop != p.shop) return error.InvalidHeroForm;
            const other = d.profiles[id].hero orelse return error.InvalidHeroForm;
            if (other.level != h.level or other.masked == h.masked or other.form == null or
                other.form.? >= d.profiles.len or &d.profiles[other.form.?] != p) return error.InvalidHeroForm;
        }
        if (h.level == 20) {
            if (h.next != 0 or p.upgrades.len != 0) return error.InvalidHero;
        } else {
            const edge = p.offer(0) orelse return error.MissingHeroLevel;
            if (h.next == 0 or edge.next >= d.profiles.len) return error.InvalidHero;
            const later = d.profiles[edge.next].hero orelse return error.MissingHeroLevel;
            if (later.level != h.level + 1) return error.InvalidHeroLevel;
        }
    }

    pub fn cost(h: Spec, xp: f32) f32 {
        if (h.next == 0) return std.math.floatMax(f32);
        return @max(11, (@as(f32, @floatFromInt(h.next)) - xp) * h.price);
    }
};

pub const Observation = struct {
    level: u32,
    maxLevel: u32 = 20,
    relativeXp: f32,
    relativeXpForNextLevel: f32,
    costToLevelUp: f32,
};

pub fn observe(m: *const Match, t: *const Tower) ?Observation {
    const h = m.profile(t).hero orelse return null;
    return .{ .level = h.level, .relativeXp = t.experience, .relativeXpForNextLevel = @floatFromInt(h.next), .costToLevelUp = h.cost(t.experience) };
}

pub fn price(m: *const Match, t: *const Tower) ?f32 {
    const h = m.profile(t).hero orelse return null;
    if (h.next == 0 or t.lifted) return null;
    return h.cost(t.experience);
}

pub fn transform(m: *Match, t: *Tower) !void {
    const hero = m.profile(t).hero orelse return error.InvalidHeroForm;
    const form = hero.form orelse return error.InvalidHeroForm;
    t.transform_at = 0;
    try m.configure(t, form, false);
    try m.abilities.bind(m, t, &.{});
    m.refresh();
}

// TowerManager.CreateTower (e1f3d0) publishes OnTowerCreated before marking
// a player as having placed a hero. The flag survives a sale. A restored
// tower counts as placed but preserves its captured level and relative XP.
pub const Player = struct {
    placed: bool = false,
    bonus: f32 = 1,

    pub fn created(player: *Player, m: *Match, t: *Tower, restored: bool) !void {
        const h = m.profile(t).hero orelse return;
        const inject = !restored and !player.placed and h.levels > 0;
        player.placed = true;
        // HeroXPBonus.OnTowerCreated (1251530) updates the entire hero pool.
        player.bonus += h.bonus;
        if (!inject) return;

        // HeroXpInjection.OnTowerCreated (1251aa0) calls UpgradeToLevel
        // (105a7f0) once, without charging for the skipped levels.
        var next = t.profile;
        for (0..h.levels) |_| next = m.data().profiles[next].offer(0).?.next;
        try promote(m, t, next, 0);
    }

    pub fn removed(player: *Player, p: *const graph.Profile) void {
        if (p.hero) |h| player.bonus -= h.bonus; // HeroXPBonus.OnTowerDestroyed (12516e0)
    }
};

fn promote(m: *Match, t: *Tower, next: u32, paid: f32) !void {
    try m.configure(t, next, false);
    t.tiers[0] = m.profile(t).hero.?.level;
    t.worth += paid;
    m.cash -= paid;
    try m.abilities.bind(m, t, &.{});
}

pub fn purchase(m: *Match, t: *Tower) !void {
    const amount = price(m, t) orelse return error.LevelUnavailable;
    if (m.cash < amount) return error.InsufficientCash;
    t.experience = 0;
    try promote(m, t, m.profile(t).offer(0).?.next, amount);
    m.refresh();
}

// Simulation.DistributeXp (bf1000) passes the unpenalized total to heroes.
// The four f32 values hash to 19d586cd649faa65... in Simulation..cctor.
pub fn roundXp(number: u32, map: i32) f32 {
    const index = number - 1;
    const base: f32 = @floatFromInt(20 * (index + 2 + (index -| 19)) + 50 * (index -| 49));
    const rates = [_]f32{ 1, 1.1, 1.2, 1.3 };
    return if (map >= 0 and map < rates.len) base * rates[@intCast(map)] else base;
}

pub fn finish(m: *Match) !void {
    var count: u32 = 0;
    for (m.towers.items) |*t| if (m.profile(t).hero != null) {
        count += 1;
    };
    if (count == 0) return;
    const amount = roundXp(m.number, m.data().map_difficulty) / @as(f32, @floatFromInt(count));
    var changed = false;
    for (m.towers.items) |*t| {
        const h = m.profile(t).hero orelse continue;
        // Tower.TransformXp (d15830) visits the original behaviors first,
        // including Silas' count (10bbec0), then any added TransformTowerXp
        // modifiers. Each modifier rounds its own multiply and add (10e8810).
        var award = amount * t.round_xp;
        for (h.transforms) |multiplier| award += award * multiplier;
        if (try give(m, t, award)) changed = true;
    }
    if (changed) m.refresh();
}

// Simulation.DistributeXpToHeroes (bf0d10) runs Tower.TransformXp before
// AddXp. Direct grants such as Adora's sacrifice bypass that round hook.
// AddXp (1059a60) applies the model rate first and the shared bonus second.
pub fn give(m: *Match, t: *Tower, amount: f32) !bool {
    const h = m.profile(t).hero orelse return false;
    if (h.next == 0 or amount < 0) return false;
    t.experience += amount * (h.scale * t.xp) * m.hero_progress.bonus;

    // CheckForLevelUp (1059cb0) consumes thresholds in order, then upgrades
    // once. Intermediate weapons and ability timers never enter the match.
    var next = t.profile;
    while (true) {
        const p = &m.data().profiles[next];
        const required: f32 = @floatFromInt(p.hero.?.next);
        if (required == 0) {
            t.experience = 0;
            break;
        }
        if (t.experience < required) break;
        t.experience -= required;
        next = p.offer(0).?.next;
    }
    if (next == t.profile) return false;
    try promote(m, t, next, 0);
    return true;
}
