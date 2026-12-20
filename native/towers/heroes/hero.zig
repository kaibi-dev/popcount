//! Hero.AddXp, CheckForLevelUp and PurchaseHeroLevelUp. The ordinary tower
//! upgrade graph supplies models, while experience replaces path currency.
const graph = @import("../../catalog/catalog.zig");
const Match = @import("../../sim/match.zig").Match;
const Tower = @import("../../sim/match.zig").Tower;
pub const Spec = @import("../../catalog/types/hero.zig").Spec;

const model = @import("../../catalog/model.zig");
const Vec = @import("../../core/track.zig").Vec;

// Child damage rolls up to the parent. Each aircraft has its own cycle,
// while its ground tower stays at the parent's position.
pub const Companion = struct {
    pub const base = 0x600000000;
    key: i64,
    parent: i64,
    name: []const u8,
    pos: Vec,
    damage: u64,
    pops: u64,
    mode: ?model.Target,
    range: f32,
    camo: bool,
    index: usize,
    item: ?*const @import("geraldo.zig").Deployment = null,

    // A WindyZone has a tower identity even though it has no firing slot.
    pub fn slots(m: *const Match) usize {
        return if (m.world) |*w| w.data.firing + m.geraldo.units.items.len else 0;
    }

    fn ground(u: *const @import("geraldo.zig").Deployment, index: usize, range: f32, camo: bool, mode: model.Target) Companion {
        return .{ .key = 0x100000000000000 + u.id, .parent = u.owner, .name = u.version.tower, .pos = u.pos, .damage = u.damage, .pops = u.pops, .mode = mode, .range = range, .camo = camo, .index = index, .item = u };
    }

    pub fn get(m: *const Match, index: usize) ?Companion {
        const w = if (m.world) |*world| world else return null;
        if (index >= w.data.firing) return null;
        const slot = w.data.weapons[index];
        if (m.geraldo.ground(slot.slot)) |u| {
            const genie = u.kind == .GenieBottle;
            const attack = w.attack(slot.attack);
            return ground(u, index - (slot.slot - u.key), if (genie) 22 else attack.reach, genie or attack.camo, if (genie) .First else slot.mode);
        }
        const stats = w.cycles[index].companion;
        const born = stats.born orelse return null;
        if (born > w.tick) return null;
        const t = m.tower(slot.owner) orelse return null;
        var child = Companion{ .key = base + @as(i64, born) * 0x100000 + t.id * 64, .parent = t.id, .name = undefined, .pos = slot.pos, .damage = stats.damage, .pops = stats.pops, .mode = .Pursuit, .range = t.range, .camo = w.attack(slot.attack).camo, .index = index };
        // SyncMutators (10e7fa0) mirrors the parent buffs. The totem
        // has no target selector and owns a separate firing cycle.
        if (w.attack(slot.attack).has(.trance)) {
            child.key += 34;
            child.name = "TranceTotem";
            child.mode = null;
            return child;
        }
        if (w.corvus) |*c| if (index == c.slot) {
            child.name = "SpiritTower";
            child.pos = c.spirits[0].pos;
            child.mode = .Strong;
            child.camo = c.sight();
            return child;
        };
        if (slot.orbit) |o| {
            if (m.profile(t).magus != null) {
                child.name = "DarkPhoenixV1";
                child.mode = slot.mode;
                // The orbit describes movement. DarkPhoenixV1 has a
                // separate tower range and two weapons sharing one ID.
                child.range = 50;
                if (born < w.tick) child.pos = slot.pos.add(o.offset).add(w.cycles[index].orbit.scaled(o.radius));
                for (w.data.weapons[0..w.data.firing], 0..) |other, j| {
                    if (j == index or other.owner != slot.owner or other.orbit == null or w.cycles[j].companion.born != born) continue;
                    child.index = @min(child.index, j);
                    child.damage += w.cycles[j].companion.damage;
                    child.pops += w.cycles[j].companion.pops;
                }
                return child;
            }
            for (m.geraldo.units.items) |u| {
                if (u.key != slot.slot or u.kind != .BottleHotSauce) continue;
                child.key += 33;
                child.name = u.version.tower;
                child.mode = slot.mode;
                child.range = w.attack(slot.attack).reach;
                child.camo = born < w.tick and t.camo;
                if (born < w.tick) child.pos = slot.pos.add(o.offset).add(w.cycles[index].orbit.scaled(o.radius));
                return child;
            }
            return null;
        }
        if (slot.air != model.none and w.data.aircraft[slot.air].reinforcement) {
            // CreateDefenceHeli (1037bf0) installs multiple attacks
            // on one child tower. Credit the child once per weapon.
            child.key += (slot.slot - @import("../air/comanche.zig").base) / 64;
            child.name = "ComancheDefenceHeli";
            child.mode = w.data.aircraft[slot.air].mode;
            for (w.data.weapons[0..w.data.firing], 0..) |other, j| {
                if (j == index or other.air != slot.air) continue;
                child.index = @min(child.index, j);
                child.damage += w.cycles[j].companion.damage;
                child.pops += w.cycles[j].companion.pops;
            }
            child.range = w.attack(w.data.weapons[child.index].attack).reach;
        } else if (slot.air != model.none and w.data.aircraft[slot.air].drone != null) {
            const swarm = slot.slot >= @import("../air/drones.zig").Swarm.base;
            child.key += @as(i64, (slot.slot % 0x100000) / 64) + (if (swarm) @as(i64, 16) else 0);
            if (swarm) child.range *= w.aircraft[slot.air].drone.range_scale;
            child.name = if (swarm) "DroneSwarmDrone" else "Drone";
        } else if (t.temple.count != 0) {
            const mode = w.data.aircraft[slot.air].mode;
            child.name = if (mode == .FigureInfinite) "SpectreVC" else if (m.profile(t).fleet[0].count > 1) "SpectreVA" else "SpectreA";
            child.mode = if (mode == .FigureInfinite) mode else .Circle;
            child.range = 1;
            if (w.clock >= t.temple.until) for (m.profile(t).support.buffs) |buff| {
                if (buff.kind == .range) child.range += buff.value;
            };
            child.camo = t.camo;
        } else if (m.profile(t).drones != null) {
            child.key += 32;
            child.name = if (slot.slot == @import("../subtower.zig").Phoenix.slot) "UCAVPerma" else "UCAV";
            child.mode = .Centered;
            child.range = 0;
        } else return null;
        return child;
    }

    pub fn at(m: *const Match, index: usize) ?Companion {
        const w = if (m.world) |*world| world else return null;
        if (index < w.data.firing) return get(m, index);
        const u = &m.geraldo.units.items[index - w.data.firing];
        const wind = u.version.wind orelse return null;
        return ground(u, index, wind.range, false, .First);
    }

    pub fn find(m: *const Match, key: i64) ?Companion {
        for (0..slots(m)) |i| {
            const c = at(m, i) orelse continue;
            if (c.key == key) return c;
        }
        return null;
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
        if (!restored) if (m.profile(t).aircraft) |cfg| {
            if (cfg.jet != null) @import("../air/jet.zig").initializeMover(&m.rng);
        };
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
