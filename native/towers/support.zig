//! Resolve tower support from base profiles in placement order. Recompute from
//! scratch after membership changes so two range providers cannot sustain a
//! cycle after a third provider disappears.
const std = @import("std");
const specs = @import("../catalog/types/support.zig");
const model = @import("../catalog/model.zig");
const match = @import("../sim/match.zig");
const Match = match.Match;
const Tower = match.Tower;
const Vec = @import("../core/track.zig").Vec;
const variants = @import("variants.zig");
const grants = @import("grants.zig");
const max_groups = specs.max_groups;

pub const Buff = specs.Buff;
pub const Mutation = specs.Mutation;

pub fn permits(m: *const Match, t: *const Tower, mutation: Mutation) bool {
    return !m.profile(t).ignore_mutators or mutation.permits(m.data().shop[t.shop].name);
}

// ShinobiTactics.Attatched (10ce600) and SelfStackingSupportCompounding
// (10bc6b0) exclude the owners already committed to the sacrifice.
fn pendingAlly(m: *const Match, source: *const Tower, t: *const Tower) bool {
    if (source.paragon == null or source.shop != t.shop or source.changed != m.tick) return false;
    for (m.pending_sacrifices.items) |owner| if (owner.id == t.id) return true;
    return false;
}

test "new support excludes pending sacrifices but includes a later same-tick placement" {
    var m: Match = undefined;
    m.tick = 12;
    var source = Tower{ .id = 1, .shop = 0, .profile = 0, .pos = .{}, .terrain = .{}, .worth = 1, .changed = m.tick };
    var victim = source;
    victim.id = 2;
    var placed = source;
    placed.id = 3;
    source.paragon = std.mem.zeroes(@import("paragon.zig").State);
    m.pending_sacrifices = .empty;
    defer m.pending_sacrifices.deinit(std.testing.allocator);
    try m.pending_sacrifices.append(std.testing.allocator, victim);
    const buff = Buff{ .group = 0, .kind = .range, .value = 1, .own = false, .everywhere = true };
    try std.testing.expect(!applies(&m, &buff, &source, &victim, 0));
    try std.testing.expect(applies(&m, &buff, &source, &placed, 0));
}

fn applies(m: *const Match, b: *const Buff, source: *const Tower, t: *const Tower, category: u32) bool {
    if (b.paragon != (t.paragon != null)) return false;
    if (pendingAlly(m, source, t)) return false;
    if (!b.own and t == source) return false;
    if (!included(b.bases, t.shop)) {
        // PCAT 117 originally restricted both Bomb Expert effects
        // (10a2850) to Bomb Shooters, omitting nearby Mortars.
        if (b.kind != .range and b.kind != .pierceScale) return false;
        if (!std.mem.eql(u8, m.data().shop[source.shop].name, "StrikerJones") or
            !std.mem.eql(u8, m.data().shop[t.shop].name, "MortarMonkey")) return false;
    }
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

pub const Zone = specs.Zone;
pub const Discount = specs.Discount;
pub const Stack = specs.Stack;

fn stackApplies(s: Stack, t: *const Tower) bool {
    if (!included(s.targets, t.shop)) return false;
    for (s.tiers, t.tiers) |bounds, tier| if (tier < bounds[0] or tier > bounds[1]) return false;
    return true;
}
pub const Allies = specs.Allies;
pub const Link = specs.Link;
pub const Opening = specs.Opening;
pub const Submerge = specs.Submerge;
pub const Nautical = specs.Nautical;
pub const Obyn = specs.Obyn;
pub const Absorb = specs.Absorb;
pub const Opolis = specs.Opolis;
pub const City = specs.City;
pub const Resistance = specs.Resistance;
pub const Config = specs.Config;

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
fn deferredZone(b: *const Buff) bool {
    return b.kind == .range or b.kind == .visibility or b.kind == .elite;
}

pub fn newZones(buffs: []const Buff) u64 {
    var result: u64 = 0;
    for (buffs) |*b| {
        if (deferredZone(b)) result |= @as(u64, 1) << @intCast(b.group);
    }
    return result;
}

// SubCommanderSupport.Initialise (10cb320) uses Support.Initialise
// (10cfbc0), so its damage and pierce follow the same first zone pass.
fn orderedZone(b: Buff) bool {
    return b.kind == .rate or b.kind == .commander;
}

pub fn rateZones(buffs: []const Buff) u64 {
    var result: u64 = 0;
    for (buffs) |b| {
        if (orderedZone(b)) result |= @as(u64, 1) << @intCast(b.group);
    }
    return result;
}

// SupportShinobiTactics.Attatched (10ce600) registers the compounding
// zone (10bc6b0). Earlier weapons process before its first ZoneEnter.
pub fn shinobi(allies: ?Allies) bool {
    return allies != null and allies.?.kind == .shinobi;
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

fn pendingRate(source: *const Tower, target: *const Tower, group: u8) bool {
    if (target == source or source.pending_rates & (@as(u64, 1) << @intCast(group)) == 0) return false;
    return target.changed < source.changed or target.id < source.id;
}

test "a newly registered rate zone precedes later weapons on its first tick" {
    var source: Tower = undefined;
    source.id = 2;
    source.changed = 10;
    source.pending_rates = rateZones(&.{.{ .kind = .commander, .group = 0, .own = false, .everywhere = true, .value = 1 }});
    var mortar: Tower = undefined;
    mortar.id = 3;
    mortar.changed = 10;
    try std.testing.expect(!pendingRate(&source, &mortar, 0));
    mortar.id = 1;
    try std.testing.expect(pendingRate(&source, &mortar, 0));
    try std.testing.expect(!pendingRate(&source, &mortar, 1));
    mortar.id = 3;
    mortar.changed = 9;
    try std.testing.expect(pendingRate(&source, &mortar, 0));
}

pub const Selection = struct {
    count: usize = 0,
    items: [@typeInfo(@FieldType(variants.Effects, "items")).array.len]*const Buff = undefined,
    failure: ?error{ OutOfMemory, TooManyMutators } = null,

    // Mutable.SortMutators (1277880) sorts descending. SortedListLite
    // (25c0700, 25c0af0) inserts at the first equal midpoint it visits.
    fn insertion(items: []const *const Buff, priority: i32) usize {
        var low: usize = 0;
        var high = items.len;
        while (low < high) {
            const mid = low + (high - low) / 2;
            const p = items[mid].priority;
            if (p == priority) return mid;
            if (p < priority) {
                high = mid;
            } else {
                if (low == mid) return high;
                low = mid;
            }
        }
        return low;
    }

    // RangeSupport.Mutate (10a3210) computes each percentage from
    // the unmodified model, including for separately summoned towers.
    pub fn supportedRange(self: *const Selection, base: f32, current: f32) f32 {
        var reach = current;
        for (self.items[0..self.count]) |buff| {
            if (buff.kind == .range) reach += if (buff.value == 0) buff.additive else base * buff.value;
        }
        return reach;
    }

    pub fn choose(m: *const Match, t: *const Tower) Selection {
        var result: Selection = .{};
        if (!m.has_buffs) return result;
        const category = m.profile(t).support.category;
        var buffer: [2048]u8 align(@alignOf(*const Buff)) = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, std.heap.page_allocator);
        const a = scratch.allocator();
        var providers: std.ArrayList(*const Buff) = .empty;
        defer providers.deinit(a);
        for (m.towers.items) |*source| {
            if (source.totem_rounds == 0) continue;
            for (m.profile(source).support.buffs) |*b| {
                // Support.Initialise (10cfbc0) registers a zone in process
                // order. Only weapons placed earlier miss its first pass.
                if (orderedZone(b.*) and pendingRate(source, t, b.group)) continue;
                if (t != source and deferredZone(b)) {
                    if (t.awaiting_zones or source.pending_zones & (@as(u64, 1) << @intCast(b.group)) != 0) continue;
                }
                if (!applies(m, b, source, t, category)) continue;
                if (!permits(m, t, b.mutation)) continue;
                providers.insert(a, insertion(providers.items, b.priority), b) catch |err| {
                    result.failure = err;
                    return result;
                };
            }
        }
        // ApplyMutation (12758b0) counts all earlier entries with this ID,
        // even skipped ones. Nonunique rate mutators have no limiter.
        var counts: [max_groups]usize = @splat(0);
        for (providers.items) |b| {
            counts[b.group] += 1;
            const limit = if (b.unique) 1 else b.stacks;
            if (limit != 0 and counts[b.group] > limit) continue;
            if (result.count == result.items.len) {
                result.failure = error.TooManyMutators;
                break;
            }
            result.items[result.count] = b;
            result.count += 1;
        }
        return result;
    }
};

fn baseRange(m: *const Match, t: *const Tower, raw: f32, effects: ?*variants.Effects) !f32 {
    if (!permits(m, t, .ordinary)) return grants.range(m, t, raw);
    const cfg = &m.profile(t).support;
    const water = if (t.terrain.water or cfg.amphibious) cfg.water else 1;
    if (effects) |e| if (water != 1) {
        try e.add(.water, water);
    };
    var reach = grants.range(m, t, raw * water) + raw * (t.area_bonus.range + t.terrain.range_bonus);
    if (effects) |e| if (t.terrain.range_bonus != 0) {
        try e.add(.range, t.terrain.range_bonus);
    };
    if (effects) |e| try @import("../maps/maps.zig").effects(t.area_bonus, e);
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
        if (count[stack.group] >= stack.limit or !stackApplies(stack, t)) continue;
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
            var reach = chosen.supportedRange(p.range, t.local_range);
            t.camo = t.area_bonus.camo or (if (t.morph) |q| q.camo or p.camo else p.camo or p.support.detect_camo);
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
                .visibility => t.camo = true,
                .freeTier => t.free_tier = @intFromFloat(@max(0, @min(b.value, 5))),
                .cooldown => t.cooldown += b.value,
                .pop => t.pop += b.value,
                .income => t.income = b.value,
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
            // LongArmOfLightMutator (15e17d0) multiplies the current
            // range, including RangeSupport (10a3210) from nearby towers.
            if (grants.find(m, t.id, .light)) |g| if (g.applies(m, t)) {
                reach *= g.effect.light.scale;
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
        if (m.profile(t).support.workshop) |w| @import("air/jet.zig").refresh(w, m, t);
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
    for (m.towers.items) |*t| if (m.profile(t).support.winter) |w| @import("frost.zig").refresh(w, m, t);
    for (m.towers.items) |*t| {
        if (t.fragments.len == 0) t.fragment_start = null else if (t.fragment_start == null) {
            t.fragment_start = m.clock;
        }
    }
    @import("../economy/commerce.zig").resolve(m);
}

// BananaCashIncreaseSupport.Mutate (10129b0) adds to CashModel's
// bonusMultiplier, independently of Monkey City's income multiplier.
pub fn bankBonus(m: *const Match, t: *const Tower) !f32 {
    const chosen = Selection.choose(m, t);
    if (chosen.failure) |err| return err;
    var bonus: f32 = 0;
    for (chosen.items[0..chosen.count]) |b| {
        if (b.kind == .bankIncome) bonus += b.value;
    }
    return bonus;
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
    return weaponEffects(m, t, false);
}

pub fn weaponEffects(m: *const Match, t: *const Tower, orbiting: bool) !variants.Effects {
    var out: variants.Effects = .{};
    const chosen = Selection.choose(m, t);
    if (chosen.failure) |err| return err;
    if (!permits(m, t, .ordinary)) {
        for (chosen.items[0..chosen.count]) |b| try out.append(.{ .kind = b.kind, .value = b.value, .additive = b.additive, .modifier = if (b.modifier) |*modifier| modifier else null });
        try grants.effects(m, t, &out, orbiting);
        return out;
    }
    try m.powers.effects(t, &out);
    // RateMultiplierPerTower.IsValidTower (1264770) excludes sub-towers.
    if (!orbiting) try m.team.effects(m, t, &out);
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
        for (chosen.items[0..chosen.count]) |buff| try out.add(buff.kind, buff.value);
        try grants.effects(m, t, &out, orbiting);
        if (m.data().setup.encounters.len != 0 and t.changed != m.tick) try t.boss.effects(&out);
        return out;
    }
    try paragonSupport(t, m.profile(t).hero != null, false, &out);
    if (m.data().geraldo) |*shop| try t.items.apply(shop, &out);
    if (t.freeze_scale != 1) try out.add(.freezeScale, t.freeze_scale);
    if (t.workshop.rate != 1) try out.add(.rateDivisor, t.workshop.rate);
    if (t.workshop.pierce != 0) try out.add(.pierce, t.workshop.pierce);
    try t.trade.effects(m, &out);
    if (t.heat) |heat| try @import("abilities/heat.zig").apply(heat, &out);
    if (t.magazine) |mag| try out.append(.{ .kind = .ammo, .value = 0, .ammo = mag.spec });
    _ = try baseRange(m, t, m.profile(t).range, &out);
    // OverrideCamoDetection.FirstUpdate (107f870) removes invisible filters
    // throughout the attack and projectile trees, including secondary shots.
    if (m.profile(t).support.detect_camo) try out.add(.visibility, 1);
    const poplust_at = try appendBuffs(&out, chosen.items[0..chosen.count]);
    var shinobi_count: u32 = 0;
    var poplust: u32 = 0;
    var first: ?Allies = null;
    var zombies: ?[2]f32 = null;
    for (m.towers.items) |*source| {
        const cfg = &m.profile(source).support;
        if (zombies == null) zombies = cfg.zombies;
        const ally = cfg.allies orelse continue;
        if (pendingAlly(m, source, t)) continue;
        if (!included(ally.targets, t.shop)) continue;
        if (source == t and ally.kind != .shinobi) continue;
        const dist = t.pos.sub(source.pos).len2();
        const limit = source.range * source.range;
        switch (ally.kind) {
            // SelfStackingSupportCompounding.Attatched (10bc6b0)
            // registers in source order on the first frame.
            .shinobi => if ((!source.pending_shinobi or source.id <= t.id) and dist <= limit and shinobi_count < ally.limit) {
                try out.add(.rate, ally.rate);
                try out.append(.{ .kind = .pierceFromBase, .value = 1 - ally.rate, .shinobi = m.profile(t).weapons });
                shinobi_count += 1;
            },
            .poplust => if (dist < limit and poplust < ally.limit) {
                if (first == null) first = ally;
                poplust += 1;
            },
        }
    }
    if (first) |v| try insertPoplust(&out, poplust_at, v, poplust);
    if (m.profile(t).support.grave) if (zombies) |z| {
        try out.append(.{ .kind = .zombies, .value = z[0], .additive = z[1] });
    };
    if (m.profile(t).sky) |cfg| if (cfg.range) |q| {
        const tier = @max(0, @trunc((t.range - q.base) / q.step));
        try out.add(.damage, @min(q.cap, tier * q.damage));
    };
    try grants.effects(m, t, &out, orbiting);
    // AdoraSunGodTransformation.Mutate (156add0) adds its bonuses
    // after Long Arm of Light scales the supported projectile (15e17d0).
    if (t.ascended != null) if (m.profile(t).ascension) |q| {
        try out.add(.damage, q.damage);
        try out.add(.pierce, q.pierce);
    };
    if (t.opening_end > m.tick) try out.add(.rate, t.opening_rate);
    if (m.data().setup.encounters.len != 0) try t.boss.effects(&out);
    return out;
}

fn appendBuffs(out: *variants.Effects, buffs: []const *const Buff) !usize {
    // PoplustSupport.UpdateMutatorForTower (10aa6e0) replaces one
    // mutator for all stacks. It shares the priority of PierceSupport
    // (10a3ab0), represented by the default priority in the catalog.
    const index = Selection.insertion(buffs, 0);
    var offset: ?usize = null;
    for (buffs, 0..) |b, i| {
        if (i == index) offset = out.count;
        try out.append(.{ .kind = b.kind, .value = b.value, .additive = b.additive, .modifier = if (b.modifier) |*modifier| modifier else null });
        if (b.kind == .commander) {
            try out.add(.pierce, b.pierce);
            if (b.damage != 0) try out.add(.damage, b.damage);
        }
    }
    return offset orelse out.count;
}

fn insertPoplust(out: *variants.Effects, offset: usize, v: Allies, stacks: u32) !void {
    const tail = out.count - offset;
    // PoplustMutator.Mutate (10a9630) scales the current pierce.
    const n: f32 = @floatFromInt(stacks);
    try out.add(.rateDivisor, 1 + n * v.rate);
    try out.add(.pierceScale, 1 + n * v.pierce);
    std.mem.rotate(variants.Effect, out.items[offset..out.count], tail);
}

test "Poplust scales pierce at the equal-priority insertion point" {
    const druid = Buff{ .kind = .pierce, .value = 1, .own = false, .everywhere = false, .group = 0 };
    const magic = Buff{ .kind = .pierce, .value = 2, .own = false, .everywhere = false, .group = 1 };
    var effects: variants.Effects = .{};
    const buffs = [_]*const Buff{ &druid, &magic };
    const offset = try appendBuffs(&effects, &buffs);
    try insertPoplust(&effects, offset, .{ .kind = .poplust, .rate = 0.15, .pierce = 0.15, .limit = 5, .targets = 1 }, 1);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var bank = variants.Bank{};
    const base = [_]model.Attack{.{ .step = 1, .lifetime = 30, .damage = 1, .pierce = 1, .radius = 1, .period = 30, .reach = 10, .camo = false, .sees_camo = false }};
    const id = try bank.derive(arena.allocator(), &base, 0, .{}, effects.slice());
    try std.testing.expectEqual(@as(f32, 4.3), bank.get(&base, id).pierce);
}

test "Elite targeting arrives with the zone, separately from reload changes" {
    const buffs = [_]Buff{
        .{ .kind = .elite, .group = 3, .value = 1, .own = true, .everywhere = true },
        .{ .kind = .rate, .group = 5, .value = 0.8, .own = true, .everywhere = true },
    };
    try std.testing.expectEqual(@as(u64, 1 << 3), newZones(&buffs));
    try std.testing.expectEqual(@as(u64, 1 << 5), rateZones(&buffs));
}
