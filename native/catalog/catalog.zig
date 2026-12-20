//! Shared, immutable game-model graph. Per-episode state lives in match.zig.
const std = @import("std");
const paragon = @import("types/paragon.zig");
const heroes = @import("types/heroes.zig");
const aircraft = @import("types/aircraft.zig");
const model = @import("model.zig");
const track = @import("../core/track.zig");
const place = @import("types/placement.zig");
const rounds = @import("types/schedule.zig");
const Allocator = std.mem.Allocator;
pub const none = model.none;
pub const max_towers = 1024;

pub const Shop = struct {
    name: []const u8,
    base: u32,
    price: f32,
    paid: f32,
    available: bool,
    remaining: ?u32,
    free: u32,
    exclusive: u32 = none,
    paragon: ?paragon.Offer = null,
    fifth: [3]u32 = @splat(1),
    shape: place.Shape,
    sites: []const place.Site,
    land: bool = false,
    water: bool = false,
    category: u32 = 0,
};

pub const Discount = struct {
    targets: u64,
    charges: i32,
    multiplier: f32,
    subtraction: f32,
};

pub const Upgrade = struct {
    path: u32,
    cost: f32,
    base: f32,
    next: u32,
};

pub const Weapon = struct {
    attack: u32,
    gate: u32 = none,
    priority: ?model.Target = null,
    starting: u32 = 0,
    local: bool = false,
    inherit: bool = false,
};

pub const Squadron = struct {
    aircraft: @import("types/air.zig").Config,
    weapons: []const Weapon,
    mode: model.Target,
    count: u32,
    interval: u32,
    reset: bool,
    pub fn validate(s: *const Squadron, d: *const Definition) !void {
        if (s.count > 64 or s.weapons.len > 64 or s.interval > model.max_frames) return error.InvalidAircraft;
        _ = try s.aircraft.setup(s.mode, .{}, 0, &.{}, 0);
        for (s.weapons) |w| if (w.attack >= d.setup.attacks.len or (w.gate != none and w.gate >= d.setup.attacks.len)) return error.InvalidWeapon;
    }
};

pub const Profile = struct {
    flanking: f32 = 0,
    hero: ?@import("types/hero.zig").Spec = null,
    corvus: ?@import("types/spells.zig").Book = null,
    heal: ?@import("types/leak.zig").Heal = null,
    blowback: f32 = 0,
    platforms: []const place.Platform = &.{},
    clear_turbo: [3]i32 = .{ -1, -1, -1 },
    collect_trap: bool = false,
    streak: ?@import("types/timing.zig").Combo = null,
    round_rate: ?struct { minimum: f32, increase: f32 } = null,
    magus: ?@import("types/weapons.zig").Magus.Config = null,
    crates: ?@import("types/income.zig").Resupply.Burst = null,
    hooks: ?@import("types/weapons.zig").Grapple.Pool = null,
    preemptive: u32 = none,
    grants_mark_priority: bool = false,
    vigilante: ?heroes.Vigilante.Spec = null,
    commerce: @import("types/income.zig").Commerce.Config = .{},
    sky: ?@import("types/sky.zig").Config = null,
    forest: ?@import("types/forest.zig").Config = null,
    abilities: []const @import("types/powers.zig").Spec = &.{},
    temple: ?@import("types/temple.zig").Spec = null,
    handler: ?@import("types/companions.zig").Handler.Config = null,
    support: @import("types/support.zig").Config = .{},
    name: []const u8,
    shop: u32,
    upgrades: []const Upgrade,
    targets: []const model.Target,
    switch_to: ?model.Target = null,
    weapons: []const Weapon,
    range: f32,
    camo: bool,
    secondary_camo: bool = false,
    provider: f32,
    supplies: bool,
    through: bool,
    height: f32,
    marks: bool = false,
    aircraft: ?@import("types/air.zig").Config = null,
    terrain_height: bool = false,
    reset_angle: ?u32 = null,
    shove: ?aircraft.Comanche.Shove = null,
    sync_priority: bool = false,
    restock: bool = false,
    paragon_delay: ?u32 = null,
    ascension: ?heroes.Adora.Ascension = null,
    permanent: ?@import("types/deployments.zig").Subtower.Spec = null,
    reinforcements: ?aircraft.Comanche.Config = null,
    fleet: []const Squadron = &.{},
    scrapper: ?@import("types/scrapper.zig").Setup = null,
    momentum: ?@import("types/timing.zig").Momentum = null,
    farm: ?u32 = null,
    round_cash: f32 = 0,
    cash_per_occupant: f32 = 0,
    ignore_mutators: bool = false,
    tech: ?@import("types/techbot.zig").Spec = null,
    beacon: ?struct { per_cast: f32, max: u32 } = null,
    round_lives: f32 = 0,
    regeneration: ?heroes.Benjamin.Regen = null,
    skim: f32 = 0,
    collector: bool = false,
    collection: @import("types/economy.zig").Collector.Rules = .{},
    farmer: ?@import("types/economy.zig").Collector.Farmer = null,
    central: f32 = 1,
    drones: ?aircraft.Drones.Fleet = null,
    aim_ability: bool = false,
    trap: bool = false,
    remaining: []const []const u8 = &.{},
    pub fn offer(p: *const Profile, path: u32) ?Upgrade {
        for (p.upgrades) |u| if (u.path == path) return u;
        return null;
    }
};

pub const Initial = struct {
    xp: f32 = 0,
    id: i64,
    profile: u32,
    pos: track.Vec,
    tiers: [3]u32,
    target: ?model.Target,
    worth: f32,
    bank: f32 = 0,
    damage: u64 = 0,
    pops: u64 = 0,
    earned: f64 = 0,
    ready: u32 = 0,
    can_sell: bool = true,
};

pub const Definition = struct {
    knowledge: ?@import("types/knowledge.zig").Spec = null,
    map_difficulty: i32 = 0,
    schema: u32,
    snapshot_hash: []const u8,
    models_hash: []const u8,
    map: []const u8,
    mode: []const u8,
    player: i64,
    start: u32,
    end: u32,
    sell: f32,
    recharge: f32,
    max_shield: f32,
    no_sell: bool,
    progressive: bool,
    setup: model.Inputs,
    lanes: []const []const u8,
    split: rounds.Splitter,
    maps: @import("types/maps.zig").Spec = .{},
    info: []const rounds.LayerInfo,
    children_first: []const u32,
    super_tag: u64,
    rounds: []const rounds.Round,
    freeplay: @import("types/freeplay.zig").Program = .{},
    profiles: []const Profile,
    degrees: ?paragon.Rules = null,
    geraldo: ?@import("types/items.zig").Shop = null,
    powers: []const @import("types/power_inventory.zig").Spec = &.{},
    shop: []const Shop,
    surfaces: []const place.Surface,
    discounts: []const Discount = &.{},
    initial: []const Initial = &.{},
    path_points: []const track.Vec = &.{},
    disconnected: []const []const u8 = &.{},
    excluded: []const []const u8 = &.{},
    abilities: []const @import("types/powers.zig").Captured = &.{},

    pub fn validate(d: *const Definition, a: Allocator, caches: []const track.Cache) !void {
        const base = &d.setup;
        try d.maps.validate(d, a);
        try @import("types/power_inventory.zig").validate(d);
        try d.freeplay.validate(d.info.len, d.end);
        // Apopalypse previews can include emissions after the victory round.
        const preview_end = if (std.mem.eql(u8, d.mode, "Apopalypse")) @max(d.end, 9999) else d.end;
        if (d.schema != 1 or d.shop.len > 64 or d.start == 0 or d.start > d.end or d.end > 1000000 or d.rounds.len == 0 or
            d.rounds.len > preview_end - d.start + 1 or d.initial.len > max_towers or d.setup.terrain.areas.len != d.surfaces.len or
            base.paths.len != d.lanes.len or base.paths.len == 0) return error.InvalidMatch;
        try base.validate(caches);
        try paragon.validate(d);
        if (d.geraldo) |*q| try q.validate(d);
        if (base.tick >= 0x7fffffff or base.frame != 0 or base.firing != 0 or base.lives <= 0 or base.layers.len != d.info.len or
            d.children_first.len != d.info.len or d.split.lanes.len == 0) return error.InvalidMatch;
        try d.split.validate(caches.len);
        try track.validateLengths(a, base.paths, d.split.connected);
        const seen = try a.alloc(bool, d.info.len);
        defer a.free(seen);
        @memset(seen, false);
        for (d.children_first) |i| {
            if (i >= seen.len or seen[i]) return error.InvalidLayer;
            for (base.layers[i].children) |id| if (!seen[id]) return error.InvalidLayer;
            seen[i] = true;
        }
        for (d.rounds) |r| {
            var count: usize = 0;
            for (r.groups) |g| {
                count += g.count;
                if (g.layer >= d.info.len or count > model.max_entities or g.start > g.end or
                    g.start < -1000000 or g.end < 0 or g.end > 1000000 or
                    g.offset < 0 or g.offset + g.end > 1000000) return error.InvalidSchedule;
            }
        }
        for (d.shop, 0..) |s, i| {
            if (s.base >= d.profiles.len or d.profiles[s.base].shop != i or s.price < 0 or s.paid < 0 or
                s.exclusive != none and s.exclusive >= d.shop.len or
                (s.shape.radius <= 0 and !(s.shape.radius == 0 and !s.available and s.category == 64 and std.mem.eql(u8, s.name, "DungeonStatue")))) return error.InvalidShop;
        }
        for (d.profiles) |*p| {
            try p.support.validate(d.shop.len);
            if (p.support.winter) |w| {
                if (w.duration < 0 or w.fragments.len > 1) return error.InvalidFrost;
                for (w.fragments) |q| if (!q.valid(d.setup.attacks.len)) return error.InvalidFragment;
            }
            if (p.commerce.cashback) |q| if (q.group >= 64 or q.cap < 0) return error.InvalidCashback;
            if (p.commerce.additional) |q| if (q.group >= 64 or q.cap < 0) return error.InvalidCashback;
            if (p.tech) |q| if (q.capacity == 0 or q.capacity > 3 or q.sentries > 6 or q.ambush < 0 or q.cooldown_speed <= 0) return error.InvalidTechBot;
            for (p.abilities) |*spec| try spec.validate(d);
            if (p.shop >= d.shop.len or p.range < 0 or p.weapons.len > 512 or p.targets.len > 32) return error.InvalidProfile;
            if (p.farm) |id| if (id >= base.economy.farms.len) return error.InvalidAccount;
            if (p.momentum) |m| if (m.threshold <= 0) return error.InvalidMomentum;
            if (p.drones) |*q| try q.validate(d, false);
            if (p.aircraft) |cfg| for (p.targets) |mode| {
                _ = try cfg.setup(mode, .{}, p.range, &.{}, 0);
            };
            if (p.corvus) |*q| if (p.hero == null or !q.valid(base.attacks.len)) return error.InvalidSpell;
            if (p.scrapper) |s| if (s.hit >= base.attacks.len or s.interval == 0 or s.speed <= 0 or p.weapons.len == 0) return error.InvalidScrapper;
            if (p.heal) |q| if (q.interval == 0 or q.amount <= 0 or q.cap <= 0) return error.InvalidHealing;
            if (p.hero) |h| try h.validate(p, d);
            if (p.shove) |q| if (q.radius <= 0 or p.aircraft == null or p.aircraft.?.heli == null) return error.InvalidShove;
            if (p.permanent) |*unit| try unit.validate(d);
            if (p.reinforcements) |*group| try group.validate(d);
            for (p.fleet) |s| try s.validate(d);
            if (p.temple) |*spec| try spec.validate(d);
            if (p.sky) |cfg| {
                if (cfg.long) |id| if (id >= base.attacks.len) return error.InvalidFocus;
                if (cfg.range) |q| if (q.step <= 0) return error.InvalidRangeDamage;
                if (cfg.winter) |q| if (q.count <= 0) return error.InvalidWinterBuff;
            }
            if (p.round_rate) |q| if (q.minimum <= 0 or q.increase < 0) return error.InvalidRoundRate;
            if (p.streak) |q| if (q.reset == 0 or q.increase < 0 or q.maximum == 0) return error.InvalidStreak;
            if (p.magus) |q| {
                if (q.capacity == 0 or q.rate <= 0 or q.threshold < 0 or q.threshold > 1 or p.permanent == null) return error.InvalidMagus;
            }
            if (p.crates) |*q| {
                // CHIMPS keeps the crate emitter and zeroes its CashModel.
                if (q.drop.amount < 0 or (q.drop.amount == 0 and base.economy.multiplier != 0)) return error.InvalidDrop;
                if (p.weapons.len == 0 or q.count == 0 or q.count > 256 or q.gap == 0 or q.drop.release == 0 or q.drop.air) return error.InvalidDrop;
            }
            if (p.hooks) |*pool| {
                try pool.spec.validate(base.attacks.len);
                if (p.weapons.len == 0 or pool.capacity == 0 or pool.capacity > 64 or pool.gap == 0 or pool.reload == 0) return error.InvalidHookPool;
            }
            if (p.preemptive != none and (p.preemptive >= base.attacks.len or p.weapons.len == 0)) return error.InvalidLauncher;
            if (p.forest) |cfg| try cfg.validate(base.effects.len, p.weapons.len);
            if (p.handler) |*cfg| try cfg.validate(p.weapons.len, d.surfaces.len);
            var paths = [3]bool{ false, false, false };
            for (p.upgrades) |u| {
                if (u.path >= 3 or paths[u.path] or u.cost < 0 or u.base < 0 or u.next >= d.profiles.len or
                    d.profiles[u.next].shop != p.shop) return error.InvalidOffer;
                paths[u.path] = true;
            }
            for (p.weapons) |w| {
                if (w.attack >= base.attacks.len or w.gate != none and w.gate >= base.attacks.len) return error.InvalidWeapon;
                if (p.targets.len == 0 and (p.weapons.len != 1 or base.attacks[w.attack].value(.trojan) == 0)) return error.InvalidProfile;
            }
        }
        for (d.initial, 0..) |t, i| {
            if (t.profile >= d.profiles.len or t.id < 0 or t.id > 0xffffffff or t.worth < 0) return error.InvalidInitialTower;
            for (d.initial[0..i]) |other| if (other.id == t.id) return error.InvalidInitialTower;
        }
    }
};

pub const Catalog = struct {
    arena: std.heap.ArenaAllocator,
    data: Definition,
    caches: []const track.Cache,
    grid: []const []const @import("types/grid.zig").Point = &.{},
    route_samples: []const track.Vec = &.{},
    last_unique: []const bool = &.{},
    refs: std.atomic.Value(usize) = .init(1),

    const placement_grid = @import("types/grid.zig");
    const Point = placement_grid.Point;

    pub fn coverage(c: *const Catalog, shop: usize, pos: track.Vec) f32 {
        const d = &c.data;
        const radius = d.profiles[d.shop[shop].base].range;
        var covered: u32 = 0;
        for (c.route_samples) |v| covered += @intFromBool(v.sub(pos).len2() <= radius * radius);
        return @as(f32, @floatFromInt(covered)) * 4;
    }

    // Score eight positions per route sample. Each lane uses the scalar
    // distance expression and counts at most one million hits, exactly
    // representable in f32. Ignore unused lanes in the final batch.
    fn scoreSites(points: []Point, samples: []const track.Vec, radius: f32) void {
        const V = @Vector(8, f32);
        const limit: V = @splat(radius * radius);
        var start: usize = 0;
        while (start < points.len) : (start += 8) {
            const batch = points[start..@min(start + 8, points.len)];
            var x: [8]f32 = @splat(0);
            var y: [8]f32 = @splat(0);
            for (batch, 0..) |p, i| {
                x[i] = p.pos.x;
                y[i] = p.pos.y;
            }
            var hits: V = @splat(0);
            for (samples) |v| {
                const dx = @as(V, x) - @as(V, @splat(v.x));
                const dy = @as(V, y) - @as(V, @splat(v.y));
                hits += @select(f32, dx * dx + dy * dy <= limit, @as(V, @splat(1)), @as(V, @splat(0)));
            }
            const scores: [8]f32 = hits * @as(V, @splat(4));
            for (batch, 0..) |*p, i| p.coverage = scores[i];
        }
    }

    fn prepareGrid(c: *Catalog) ![]const []const Point {
        const a = c.arena.allocator();
        const d = &c.data;
        const sites = try a.alloc([]const Point, d.shop.len);
        // Equal-distance sampling prevents densely authored turns dominating the score.
        var track_points: std.ArrayList(track.Vec) = .empty;
        defer track_points.deinit(std.heap.page_allocator);
        for (d.setup.paths, c.caches) |path, cache| {
            if (!path.active) continue;
            var distance = @max(0, path.spawn);
            while (distance < path.leak) : (distance += 4) {
                if (track_points.items.len == 1000000) return error.RouteLimit;
                try track_points.append(std.heap.page_allocator, path.point(cache, distance));
            }
        }
        c.route_samples = try a.dupe(track.Vec, track_points.items);
        for (d.shop, sites, 0..) |item, *out, shop| {
            const points = try a.alloc(Point, item.sites.len);
            for (item.sites, points) |p, *q| {
                const valid = p.valid and (d.surfaces.len == 0 or place.location(d.setup.terrain.areas, d.surfaces, @intCast(shop), item.shape, &.{}, p.pos, .{}) != null);
                q.* = .{ .pos = p.pos, .valid = valid, .coverage = 0 };
            }
            scoreSites(points, c.route_samples, d.profiles[item.base].range);
            Point.sort(points);
            out.* = points;
        }
        return sites;
    }

    pub fn prepare(c: *Catalog) !void {
        try c.data.validate(c.arena.allocator(), c.caches);
        c.last_unique = try c.data.setup.lastUniqueMutators(c.arena.allocator());
        c.grid = try c.prepareGrid();
    }
    pub fn retain(c: *Catalog) void {
        _ = c.refs.fetchAdd(1, .monotonic);
    }
    pub fn release(c: *Catalog) void {
        if (c.refs.fetchSub(1, .acq_rel) == 1) {
            c.arena.deinit();
            std.heap.page_allocator.destroy(c);
        }
    }
};

test "batched site coverage matches scalar distances at boundaries and tails" {
    const samples = [_]track.Vec{ .{ .x = 13, .y = -7 }, .{ .x = 3, .y = -4 }, .{ .x = -1, .y = -7 } };
    var points: [23]Catalog.Point = undefined;
    for (&points, 0..) |*point, i| {
        point.* = .{ .pos = .{ .x = @floatFromInt(i), .y = if (i % 3 == 0) -11 else -7 }, .valid = true, .coverage = 0 };
    }
    Catalog.scoreSites(&points, &samples, 5);
    for (points) |point| {
        var expected: f32 = 0;
        for (samples) |v| {
            if (v.sub(point.pos).len2() <= 25) expected += 4;
        }
        try std.testing.expectEqual(expected, point.coverage);
    }
}
