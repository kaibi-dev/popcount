//! Resolve tower support from base profiles in placement order. Recompute from
//! scratch after membership changes so two range providers cannot sustain a
//! cycle after a third provider disappears.
const std = @import("std");
const graph = @import("../catalog/catalog.zig");
const model = @import("../catalog/model.zig");
const match = @import("../sim/match.zig");
const Match = match.Match;
const Tower = match.Tower;
const Vec = @import("../core/track.zig").Vec;
const variants = @import("variants.zig");
const grants = @import("grants.zig");
const none = model.none;
const max_groups = 64;

pub const Buff = struct {
    group: u8,
    kind: variants.Kind,
    value: f32,
    additive: f32 = 0,
    stacks: u32 = 1,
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

    fn applies(b: *const Buff, source: *const Tower, t: *const Tower, category: u32) bool {
        if (b.paragon != (t.paragon != null)) return false;
        if ((!b.own and t == source) or !included(b.bases, t.shop)) return false;
        for (b.sets) |mask| if (category & mask == 0) return false;
        // FilterHighestTowerTier.FilterTowerModel and FilterInTowerTiers.FilterTowerModel.
        if (b.highest) |bounds| if (t.tier() < bounds[0] or t.tier() > bounds[1]) return false;
        if (b.tiers) |tiers| {
            for (tiers, t.tiers) |bounds, tier| if (tier < bounds[0] or tier > bounds[1]) return false;
        }
        if (b.water and !t.terrain.water) return false;
        if (b.requires_totem and source.totem == null) return false;
        const center = if (b.totem) source.totem orelse source.pos else source.pos;
        return b.everywhere or within(center, t.pos, b.radius orelse source.range);
    }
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

    fn applies(s: Stack, t: *const Tower) bool {
        if (!included(s.targets, t.shop)) return false;
        for (s.tiers, t.tiers) |bounds, tier| if (tier < bounds[0] or tier > bounds[1]) return false;
        return true;
    }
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
    winter: ?@import("frost.zig").Winter = null,
    workshop: ?@import("air/jet.zig").Workshop = null,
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

fn included(mask: u64, shop: u32) bool {
    return mask & (@as(u64, 1) << @intCast(shop)) != 0;
}
pub fn within(a: Vec, b: Vec, r: f32) bool {
    return a.sub(b).len2() <= r * r;
}

pub fn frozen(m: *const Match, pos: Vec) ?f32 {
    if (!m.ice) return null;
    for (m.towers.items) |*source| {
        if (source.passenger) continue;
        const cfg = &m.profile(source).support;
        if (cfg.ice > 0 and within(source.pos, pos, cfg.ice)) return cfg.height;
    }
    return null;
}

pub fn pool(m: *const Match, pos: Vec, exclude: i64) ?f32 {
    if (!m.pools) return null;
    for (m.towers.items) |*source| {
        if (source.id == exclude or source.passenger) continue;
        const cfg = &m.profile(source).support;
        if (cfg.pool > 0 and within(source.pos, pos, cfg.pool)) return cfg.height;
    }
    return null;
}

pub fn discount(m: *const Match, pos: Vec, tier: u32, owner: i64, shop: u32, tiers: [3]u32) f32 {
    var total = @import("../maps/maps.zig").bonus(m, pos, shop).discount;
    if (!m.has_discounts) return total;
    var count: [max_groups]u32 = @splat(0);
    for (m.towers.items) |*source| {
        if (m.profile(source).support.winter) |w| {
            if (tier == 5 and w.ice == shop) total += w.discount;
        }
        if (m.profile(source).support.workshop) |w| {
            if (w.applies(shop, tiers) and within(source.pos, pos, source.range)) {
                total += w.discount;
                if (tier == 5) total += source.workshop.t5;
            }
        }
        for (m.profile(source).support.discounts) |d| {
            if (d.targets & (@as(u64, 1) << @intCast(shop)) == 0) continue;
            if (!d.own and source.id == owner or tier < d.low or tier > d.high or count[d.group] >= d.limit) continue;
            if (!d.everywhere and !within(source.pos, pos, source.range)) continue;
            count[d.group] += 1;
            total += d.amount;
        }
    }
    return total;
}

pub fn absorbs(source: *const Tower, target: *const Tower, shop: u32, reach: f32) bool {
    return target.shop == shop and @reduce(.Max, @as(@Vector(3, u32), target.tiers)) < 5 and
        source.pos.sub(target.pos).len2() < reach * reach;
}

// Support.Initialise (10cfbc0) registers a Zoned<Tower>. Sampling the
// factory fills the zone's candidates (29aac50). The new zone
// becomes visible on Process (29ab3a0), after same-tick shop actions.
pub fn newZones(buffs: []const Buff) u64 {
    var result: u64 = 0;
    for (buffs) |b| {
        if (b.kind == .range or b.kind == .visibility) result |= @as(u64, 1) << @intCast(b.group);
    }
    return result;
}

pub fn rateZones(buffs: []const Buff) u64 {
    var result: u64 = 0;
    for (buffs) |b| {
        if (b.kind == .rate) result |= @as(u64, 1) << @intCast(b.group);
    }
    return result;
}

pub fn processZones(m: *Match) void {
    if (!m.has_buffs and !m.has_stacks) return;
    var changed = false;
    for (m.towers.items) |*source| if (source.pending_zones != 0 or source.pending_stack or source.awaiting_zones) {
        source.pending_stack = false;
        source.awaiting_zones = false;
        source.pending_zones = 0;
        changed = true;
    };
    if (changed) m.refresh();
}

const Selection = struct {
    count: usize = 0,
    items: [max_groups]*const Buff = undefined,

    fn choose(m: *const Match, t: *const Tower) Selection {
        var result: Selection = .{};
        if (!m.has_buffs or m.profile(t).ignore_mutators) return result;
        const category = m.profile(t).support.category;
        var slots: [max_groups]u8 = @splat(0);
        var counts: [max_groups]u32 = @splat(0);
        for (m.towers.items) |*source| {
            if (source.totem_rounds == 0) continue;
            for (m.profile(source).support.buffs) |*b| {
                // A newly registered rate zone runs after weapons already
                // in the process list. Existing zones update in place.
                if (b.kind == .rate and t != source and source.pending_rates & (@as(u64, 1) << @intCast(b.group)) != 0) continue;
                if (t != source and (b.kind == .range or b.kind == .visibility)) {
                    if (t.awaiting_zones or source.pending_zones & (@as(u64, 1) << @intCast(b.group)) != 0) continue;
                }
                if (!b.applies(source, t, category)) continue;
                const slot = slots[b.group];
                if (slot == 0 or counts[b.group] < b.stacks) {
                    if (result.count == max_groups) continue;
                    counts[b.group] += 1;
                    result.items[result.count] = b;
                    result.count += 1;
                    slots[b.group] = @intCast(result.count);
                } else {
                    const old = result.items[slot - 1];
                    if (if (b.kind == .rate) b.value < old.value else b.value > old.value) result.items[slot - 1] = b;
                }
            }
        }
        return result;
    }
};

fn baseRange(m: *const Match, t: *const Tower, raw: f32, effects: ?*variants.Effects) !f32 {
    if (m.profile(t).ignore_mutators) return raw;
    const cfg = &m.profile(t).support;
    const water = if (t.terrain.water or cfg.amphibious) cfg.water else 1;
    if (effects) |e| if (water != 1) {
        try e.add(.water, water);
    };
    var reach = grants.range(m, t, raw * water) + raw * (t.area_bonus.range + t.terrain.range_bonus);
    if (effects) |e| if (t.terrain.range_bonus != 0) {
        try e.add(.range, t.terrain.range_bonus);
    };
    if (effects) |e| try t.area_bonus.effects(e);
    if (t.items.potion.level >= 2) reach *= t.items.range(&m.data().geraldo.?);
    if (t.vigilante.expires != 0) if (m.profile(t).vigilante) |v| {
        reach += v.range;
        if (effects) |e| {
            try e.append(.{ .kind = .range, .value = 0, .additive = v.range });
            try e.add(.rate, v.rate);
        }
    };
    if (t.focus) if (m.profile(t).sky) |sky| if (sky.focus) |q| {
        reach *= q.range;
        if (effects) |e| {
            try e.add(.rangeScale, q.range);
            try e.add(.rate, q.rate);
            try e.add(.lifetime, q.range);
        }
    };
    var count: [max_groups]u32 = @splat(0);
    if (m.has_stacks) for (m.towers.items) |*source| {
        const stack = m.profile(source).support.stack orelse continue;
        // SelfStackingSupportCompounding.Attatched (10bc6b0) registers
        // a zone. Its first pass applies to the source too, after setup.
        if (source.pending_stack or t.awaiting_zones) continue;
        if (count[stack.group] >= stack.limit or !stack.applies(t)) continue;
        const factor = 1 + stack.multiplier;
        reach *= factor;
        count[stack.group] += 1;
        if (effects) |e| try e.add(.stack, factor);
    };
    return reach;
}

pub fn resolve(m: *Match) void {
    m.has_buffs = false;
    m.has_stacks = false;
    m.mark_priority = false;
    m.has_discounts = false;
    m.ice = false;
    m.pools = false;
    m.platforms = false;
    var providers: usize = 0;
    var submerged: f32 = 0;
    var paragon_bonus: f32 = 0;
    var obyn: ?*const Obyn = null;
    for (m.towers.items) |*t| {
        const cfg = &m.profile(t).support;
        t.workshop = .{};
        t.fragments = &.{};
        t.freeze_scale = 1;
        m.has_discounts = m.has_discounts or cfg.discounts.len != 0 or cfg.workshop != null or cfg.winter != null;
        m.ice = m.ice or cfg.ice > 0;
        m.pools = m.pools or cfg.pool > 0;
        m.platforms = m.platforms or m.profile(t).platforms.len != 0;
        m.has_stacks = m.has_stacks or cfg.stack != null;
        m.mark_priority = m.mark_priority or m.profile(t).grants_mark_priority;
        providers += cfg.buffs.len;
        if (cfg.obyn) |*q| obyn = q;
        if (t.mode == .Submerge) if (cfg.submerge) |q| {
            submerged = @max(submerged, q.globalScale);
            paragon_bonus = @max(paragon_bonus, q.paragon);
        };
    }
    m.has_buffs = providers > 0;
    for (m.towers.items) |*t| {
        if (!m.mark_priority) t.prefer_marked = false;
        t.morph = grants.morph(m, t);
        t.area_bonus = @import("../maps/maps.zig").bonus(m, t.pos, t.shop);
        t.local_range = baseRange(m, t, if (t.morph) |q| q.range else m.profile(t).range, null) catch unreachable;
        if (m.primordial) |s| if (t.id == s.owner) {
            t.local_range *= s.spec.range;
        };
        t.range = t.local_range;
    }
    for (0..providers + 1) |_| {
        var changed = false;
        for (m.towers.items) |*t| {
            const p = m.profile(t);
            const chosen = Selection.choose(m, t);
            var reach = t.local_range;
            t.camo = t.area_bonus.camo or (if (t.morph) |q| q.camo else p.camo or p.support.detect_camo);
            for (m.abilities.grants.items) |g| if (g.applies(m, t) and (g.kind() == .takeAim or (g.kind() == .turbo and g.effect.turbo.camo) or (g.kind() == .zone and g.effect.zone.buff.kind == .visibility))) {
                t.camo = true;
            };
            t.free_tier = 0;
            t.cooldown = t.area_bonus.cooldown - 1;
            t.elite = null;
            t.mode_count = 0;
            t.supplier = -1;
            t.income = 1;
            t.pop = 1 + p.support.cash;
            for (chosen.items[0..chosen.count]) |b| switch (b.kind) {
                .range => reach += if (b.value == 0) b.additive else p.range * b.value,
                .visibility => t.camo = true,
                .freeTier => t.free_tier = @intFromFloat(@max(0, @min(b.value, 5))),
                .cooldown => t.cooldown += b.value,
                .pop => t.pop += b.value,
                .income => t.income = b.value,
                .bankIncome => t.income *= 1 + b.value,
                .elite => {
                    t.elite = b.value;
                    t.grantMode(p, .Elite);
                },
                .sniperFocus => {
                    for (m.towers.items) |*ally| if (ally.paragon != null and ally.shop == t.shop) {
                        t.supplier = ally.id;
                        t.grantMode(p, .SniperParagonElite);
                        break;
                    };
                },
                else => {},
            };
            if (t.items.fertilizer.level != 0) t.income *= m.data().geraldo.?.fertilizer.cashScale;
            if (t.items.potion.level != 0) t.camo = true;
            // MutatorCashGen (1178890) neutralizes generated cash on
            // ordinary towers without touching the round reward.
            if (m.primordial != null and t.paragon == null) {
                t.income = 0;
                t.pop = 1;
            }
            if (t.range != reach) changed = true;
            t.range = reach;
        }
        if (!changed) break;
    }
    for (m.towers.items) |*t| {
        if (m.profile(t).support.workshop) |w| w.refresh(m, t);
        var nearby: f32 = 0;
        t.xp = 1;
        t.round_xp = 1;
        t.nautical = null;
        t.obyn = if (std.mem.eql(u8, m.data().shop[t.shop].name, "ObynGreenfoot")) obyn else null;
        for (m.towers.items) |*source| {
            if (t == source or source.mode != .Submerge) continue;
            const sub = m.profile(source).support.submerge orelse continue;
            if (!within(t.pos, source.pos, source.range)) continue;
            if (t.terrain.water) nearby = @max(nearby, sub.local);
            t.xp = @max(t.xp, sub.xp);
            if (m.profile(source).support.nautical) |*aura| {
                if (m.profile(t).hero != null) {
                    t.xp *= aura.heroXp;
                    t.nautical = aura;
                } else if (source.shop == t.shop and t.paragon == null) t.nautical = aura;
            }
        }
        t.cooldown += if (t.paragon == null) submerged + nearby else paragon_bonus;
        t.xp += t.area_bonus.xp - 1;
        const targets = t.modesFor(m.profile(t));
        if ((t.mode == .Elite or t.mode == .SniperParagonElite) and std.mem.findScalar(model.Target, targets, t.mode.?) == null)
            t.mode = if (targets.len > 0) targets[0] else null;
    }
    for (m.towers.items) |*t| if (m.profile(t).support.winter) |w| w.refresh(m, t);
    for (m.towers.items) |*t| {
        if (t.fragments.len == 0) t.fragment_start = null else if (t.fragment_start == null) {
            t.fragment_start = m.clock;
        }
    }
    @import("../economy/commerce.zig").resolve(m);
}

pub fn wrathStart(m: *const Match, t: *const Tower) f32 {
    const chosen = Selection.choose(m, t);
    for (chosen.items[0..chosen.count]) |b| if (b.kind == .wrathStart) return b.value;
    return 0;
}

// MonkeySubParagonSupport.Mutate (1078910) adds a multiple of the
// unmodified damage, excludes First Strike, and multiplies the hero rate.
pub fn paragonSupport(t: *const Tower, hero: bool, active: bool, out: *variants.Effects) !void {
    if (t.nautical) |q| {
        try out.append(.{ .kind = .nautical, .value = if (hero) q.heroDamage else q.damage, .additive = if (hero) q.heroPierce else q.pierce });
        if (hero) try out.add(.rate, q.heroRate);
    }
    if (t.obyn) |q| try out.append(.{ .kind = .obyn, .value = if (active) q.brambles else q.damage, .obyn = q });
}

pub fn effectsFor(m: *const Match, t: *const Tower) !variants.Effects {
    var out: variants.Effects = .{};
    if (m.profile(t).ignore_mutators) return out;
    try m.powers.effects(t, &out);
    try m.team.effects(m, t, &out);
    if (t.paragon) |p| {
        try out.append(.{ .kind = .paragon, .value = @floatFromInt(p.value.degree), .degrees = &m.data().degrees.? });
        if (m.primordial) |s| if (t.id == s.owner) {
            try out.append(.{ .kind = .primordial, .value = s.spec.range, .additive = s.spec.spread });
        };
        if (t.trade.rate != 1) try out.add(.rate, t.trade.rate);
        if (m.profile(t).round_rate) |q| if (p.rounds != 0) {
            try out.append(.{ .kind = .roundRate, .value = 1 + q.increase * @as(f32, @floatFromInt(p.rounds)), .additive = q.minimum });
        };
        if (t.magazine) |mag| try out.append(.{ .kind = .ammo, .value = 0, .additive = 1, .ammo = mag.spec });
        const picked = Selection.choose(m, t);
        for (picked.items[0..picked.count]) |buff| try out.add(buff.kind, buff.value);
        try grants.effects(m, t, &out);
        if (m.data().setup.encounters.len != 0) try t.boss.effects(&out);
        return out;
    }
    try paragonSupport(t, m.profile(t).hero != null, false, &out);
    if (m.data().geraldo) |*shop| try t.items.apply(shop, &out);
    try t.temple.effects(&out);
    if (t.freeze_scale != 1) try out.add(.freezeScale, t.freeze_scale);
    if (t.workshop.rate != 1) try out.add(.rateDivisor, t.workshop.rate);
    if (t.workshop.pierce != 0) try out.add(.pierce, t.workshop.pierce);
    if (t.ascended != null) if (m.profile(t).ascension) |q| {
        try out.add(.damage, q.damage);
        try out.add(.pierce, q.pierce);
    };
    try t.trade.effects(m, &out);
    if (t.heat) |heat| try heat.apply(&out);
    if (t.magazine) |mag| try out.append(.{ .kind = .ammo, .value = 0, .ammo = mag.spec });
    _ = try baseRange(m, t, m.profile(t).range, &out);
    const chosen = Selection.choose(m, t);
    // OverrideCamoDetection.FirstUpdate (107f870) removes invisible filters
    // throughout the attack and projectile trees, including secondary shots.
    if (m.profile(t).support.detect_camo) try out.add(.visibility, 1);
    for (chosen.items[0..chosen.count]) |b| {
        try out.append(.{ .kind = b.kind, .value = b.value, .additive = b.additive, .modifier = if (b.modifier) |*modifier| modifier else null });
        if (b.kind == .commander) {
            try out.add(.pierce, b.pierce);
            if (b.damage != 0) try out.add(.damage, b.damage);
        }
    }
    var shinobi: u32 = 0;
    var poplust: u32 = 0;
    var first: ?Allies = null;
    var zombies: ?[2]f32 = null;
    for (m.towers.items) |*source| {
        const cfg = &m.profile(source).support;
        if (zombies == null) zombies = cfg.zombies;
        const ally = cfg.allies orelse continue;
        if (!included(ally.targets, t.shop)) continue;
        if (source == t and ally.kind != .shinobi) continue;
        const dist = t.pos.sub(source.pos).len2();
        const limit = source.range * source.range;
        switch (ally.kind) {
            .shinobi => if (dist <= limit and shinobi < ally.limit) {
                try out.add(.rate, ally.rate);
                try out.add(.pierceFromBase, 1 - ally.rate);
                shinobi += 1;
            },
            .poplust => if (dist < limit and poplust < ally.limit) {
                if (first == null) first = ally;
                poplust += 1;
            },
        }
    }
    if (first) |v| {
        const n: f32 = @floatFromInt(poplust);
        try out.add(.rateDivisor, 1 + n * v.rate);
        try out.add(.pierceScale, 1 + n * v.pierce);
    }
    if (m.profile(t).support.grave) if (zombies) |z| {
        try out.append(.{ .kind = .zombies, .value = z[0], .additive = z[1] });
    };
    if (m.profile(t).sky) |cfg| if (cfg.range) |q| {
        const tier = @max(0, @trunc((t.range - q.base) / q.step));
        try out.add(.damage, @min(q.cap, tier * q.damage));
    };
    try grants.effects(m, t, &out);
    if (t.opening_end > m.tick) try out.add(.rate, t.opening_rate);
    if (m.data().setup.encounters.len != 0) try t.boss.effects(&out);
    return out;
}
