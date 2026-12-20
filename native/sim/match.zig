//! An episode owns its clock, shop, controls, RNG and every mutable entity.
//! Installing a new round or applying a structural edit replaces the world
//! in a second arena. A failed build never releases the current arena.
const std = @import("std");
const round = @import("round.zig");
const graph = @import("../catalog/catalog.zig");
const model = @import("../catalog/model.zig");
const Phoenix = @import("../towers/subtower.zig").Phoenix;
const place = @import("../maps/placement.zig");
const activate = @import("../towers/abilities/activate.zig");
const bind = @import("binding.zig");
const support = @import("../towers/support.zig");
const hero = @import("../towers/heroes/hero.zig");
const redeploy = @import("../towers/air/redeploy.zig");
const AbilityTrack = @import("../towers/supply.zig").AbilityTrack;
const deployment = @import("../towers/deployment.zig");
const handler = @import("../towers/handler.zig");
const track = @import("../core/track.zig");
const Vec = track.Vec;
const World = @import("world.zig").World;
const Stream = @import("../core/random.zig").Stream;
const heap = std.heap.page_allocator;
const Arena = std.heap.ArenaAllocator;
const none = model.none;

pub const Phase = enum { playing, victory, defeat };
pub const Op = enum(u32) { start, place, upgrade, target, sell, cursor, aim, collect, ability, merge, pet, level, remove, gizmo, spell, item, focus, marked, deposit, toggle, paragon, power, link, ambush };
pub const Action = extern struct {
    op: u32,
    shop: u32 = none,
    id: i64 = -1,
    path: u32 = none,
    previous: u32 = 0,
    pos: Vec = .{},
    target: i64 = -1,
    second: Vec = .{},
    points: u32 = 0,
};
pub const Stock = struct { free: u32, remaining: ?u32 };
pub const Tower = struct {
    placed_round: u32 = 1,
    techbot: ?@import("../powers/techbot.zig").Device = null,
    farm_link: i64 = -1,
    beacon_uses: u32 = 0,
    totem_rounds: ?u32 = null,
    area_bonus: @import("../maps/maps.zig").Buff = .{},
    suspended_by: ?u32 = null,
    id: i64,
    shop: u32,
    profile: u32,
    pos: Vec,
    terrain: place.Location,
    tiers: [3]u32 = @splat(0),
    mode: ?model.Target = null,
    wing_order: u64 = 0,
    worth: f32,
    damage: u64 = 0,
    pops: u64 = 0,
    earned: f64 = 0,
    bank: f32 = 0,
    interest: f32 = 0,
    deposited: f32 = 0,
    sellable: bool = true,
    boss: @import("../boss/towers.zig").Modifiers = .{},
    items: @import("../powers/consumables.zig").Buffs = .{},
    cape: bool = false,
    paragon: ?@import("../towers/paragon.zig").State = null,
    trade: @import("../economy/commerce.zig").State = .{},
    ready: u32 = 0,
    changed: u32 = 0,
    mid_round: bool = false,
    generation: u32 = 0,
    initial_lives: f32 = 0,
    loss_origin: f32 = 0,
    first_bursts: []const u32 = &.{},
    crits: []const u32 = &.{},
    ability_tracks: ?[]AbilityTrack = null,
    track_start: []const i64 = &.{},
    weapon_order: []const u32 = &.{},
    phoenix: ?Phoenix = null,
    patterns: []const deployment.Pattern = &.{},
    pointer: @import("../towers/supply.zig").Pointer = .{},
    saved_lock: ?@import("../towers/abilities/aim_abilities.zig").Lock = null,
    waypoints: [2]Vec = .{ .{}, .{} },
    point_count: u32 = 0,
    guidance: u32 = 0,
    focus: bool = false,
    pursuit: bool = false,
    fragments: []const @import("../towers/frost.zig").Fragments = &.{},
    fragment_start: ?u32 = null,
    freeze_scale: f32 = 1,
    workshop: @import("../towers/air/jet.zig").Bonuses = .{},
    prefer_marked: bool = false,
    magazine: ?@import("../economy/resupply.zig").Magazine = null,
    range: f32 = 0,
    camo: bool = false,
    income: f32 = 1,
    pop: f32 = 1,
    local_range: f32 = 0,
    pending_zones: u64 = 0,
    pending_stack: bool = false,
    pending_rates: u64 = 0,
    pending_shinobi: bool = false,
    pending_flagship: bool = false,
    awaiting_zones: bool = false,
    free_tier: u32 = 0,
    cooldown: f32 = 0,
    xp: f32 = 1,
    round_xp: f32 = 1,
    experience: f32 = 0,
    elite: ?f32 = null,
    supplier: i64 = -1,
    nautical: ?*const @import("../towers/support.zig").Nautical = null,
    obyn: ?*const @import("../towers/support.zig").Obyn = null,
    modes: [@typeInfo(model.Target).@"enum".field_names.len]model.Target = undefined,
    mode_count: u8 = 0,

    totem: ?Vec = null,
    totem_end: u32 = 0,
    opening_rate: f32 = 1,
    opening_end: u32 = 0,
    trip: ?redeploy.Trip = null,
    lifted: bool = false,
    passenger: bool = false,
    resume_at: u32 = 0,
    transform_at: u32 = 0,
    defence: @import("../towers/air/comanche.zig").State = .{},
    ascended: ?u32 = null,
    heat: ?@import("../towers/abilities/heat.zig").State = null,
    vigilante: @import("../towers/heroes/vigilante.zig").State = .{},
    recovery: @import("../bloons/leak.zig").State = .{},
    city_rounds: u32 = 0,
    crates: ?@import("../economy/economy.zig").Crates = null,
    temple: @import("../towers/temple.zig").State = .{},
    resolved: ?*const graph.Profile = null,
    handler: ?*@import("../towers/handler.zig").State = null,

    forest: ?@import("../towers/forest.zig").Plant = null,
    morph: ?*const @import("../powers/powers.zig").Morph = null,

    pub fn modesFor(t: *const Tower, p: *const graph.Profile) []const model.Target {
        return if (t.mode_count > 0) t.modes[0..t.mode_count] else p.targets;
    }

    pub fn grantMode(t: *Tower, p: *const graph.Profile, mode: model.Target) void {
        if (p.targets.len == 0 or std.mem.findScalar(model.Target, t.modesFor(p), mode) != null) return;
        if (t.mode_count == 0) {
            @memcpy(t.modes[0..p.targets.len], p.targets);
            t.mode_count = @intCast(p.targets.len);
        }
        t.modes[t.mode_count] = mode;
        t.mode_count += 1;
    }

    pub fn tier(t: *const Tower) u32 {
        return @max(t.tiers[0], t.tiers[1], t.tiers[2]);
    }

    pub fn sale(t: Tower, factor: f32) f32 {
        // Tower.get_SaleValue (d19150) applies sellValueMultiplier after
        // zone bonuses. A zero catalog multiplier disables those too.
        if (factor == 0 and t.boss.resale == 0) return 0;
        // TowerManager.TransformSellAmount (e258f0) subtracts active
        // WorthReduction multipliers after the normal resale cap.
        const scale = @min(t.trade.cap, factor + t.trade.resale) - t.boss.resale;
        return @ceil(@min(10000000, t.worth * (if (scale == 0 and t.boss.resale != 0) factor else scale)));
    }
};

pub const Match = struct {
    catalog: *graph.Catalog,
    preview: ?*@import("freeplay.zig").Preview = null,
    storage: Arena,
    arenas: [2]Arena,
    output: Arena,
    current: u1 = 0,
    world: ?World = null,
    events: ?*@import("events.zig").Buffer = null,
    dirty: bool = false,
    ready_for_round: bool = false,
    overlap: @import("overlap.zig").State = .{},
    phase: Phase = .playing,
    active: bool = false,
    number: u32,
    tick: u32,
    frame: u32 = 0,
    clock: u32 = 0,
    next_id: i64 = 1,
    wing_sequence: u64 = 0,
    next_bloon: u32 = 1,
    next_shot: u32 = 1,
    frames_fired: u64 = 0,
    lives: f64,
    shield: f64,
    extra_shield: f64 = 0,
    cash: f64,
    leaked: bool = false,
    cursor: ?Vec = null,
    rng: Stream,
    towers: std.ArrayList(Tower) = .empty,
    pending_sacrifices: std.ArrayList(Tower) = .empty,
    stock: []Stock,
    discounts: []graph.Discount,
    team: @import("knowledge.zig").Team = .{},
    loans: []@import("../economy/economy.zig").Loan = &.{},
    bank: @import("../towers/variants.zig").Bank = .{},
    abilities: @import("../towers/abilities/casting.zig").State = .{},
    geraldo: @import("../towers/heroes/geraldo.zig").Store = .{},
    powers: @import("../powers/power_inventory.zig").State = .{},
    primordial: ?@import("../towers/primordial.zig").State = null,
    corvus: ?@import("../towers/heroes/corvus.zig").Manager = null,
    recipes: @import("../towers/mixture.zig").Recipes = .{},
    has_buffs: bool = false,
    has_stacks: bool = false,
    mark_priority: bool = false,
    has_discounts: bool = false,
    ice: bool = false,
    pools: bool = false,
    platforms: bool = false,
    maps: @import("../maps/maps.zig").State = .{},
    hero_progress: hero.Player = .{},

    pub fn baseDefinition(m: *const Match) *const graph.Definition {
        return if (m.preview) |v| &v.data else &m.catalog.data;
    }

    pub fn data(m: *const Match) *const graph.Definition {
        return m.maps.view orelse m.baseDefinition();
    }

    pub fn create(c: *graph.Catalog, seed: ?i32) !*Match {
        const m = try heap.create(Match);
        c.retain();
        const d = &c.data;
        m.* = .{ .catalog = c, .storage = .init(heap), .arenas = .{ .init(heap), .init(heap) }, .output = .init(heap), .number = d.start, .tick = d.setup.tick, .lives = d.setup.lives, .shield = d.setup.shield, .cash = d.setup.cash, .rng = Stream.init(seed orelse d.setup.seed), .stock = &.{}, .discounts = &.{} };
        errdefer m.destroy();
        try m.reset(seed);
        return m;
    }

    pub fn reset(m: *Match, seed: ?i32) !void {
        const d = &m.catalog.data;
        const preview = try @import("freeplay.zig").Preview.create(d, seed);
        if (m.preview) |v| v.release();
        m.world = null;
        _ = m.storage.reset(.retain_capacity);
        _ = m.output.reset(.retain_capacity);
        for (&m.arenas) |*arena| _ = arena.reset(.retain_capacity);
        m.* = .{ .catalog = m.catalog, .storage = m.storage, .arenas = m.arenas, .output = m.output, .number = d.start, .tick = d.setup.tick, .lives = d.setup.lives, .shield = d.setup.shield, .cash = d.setup.cash, .rng = Stream.init(seed orelse d.setup.seed), .stock = &.{}, .discounts = &.{}, .next_bloon = d.setup.next_bloon, .next_shot = d.setup.next_shot };
        const alloc = m.storage.allocator();
        m.preview = preview;
        try m.bank.bindElite(alloc, &d.setup);
        m.powers = .init(d.powers);
        m.maps = try @import("../maps/maps.zig").State.init(m.baseDefinition(), alloc);
        m.stock = try alloc.alloc(Stock, d.shop.len);
        m.discounts = try alloc.dupe(graph.Discount, d.discounts);
        for (m.stock, d.shop) |*stock, item| stock.* = .{ .free = item.free, .remaining = item.remaining };
        for (d.initial) |q| {
            const shop = d.profiles[q.profile].shop;
            var t = Tower{ .id = q.id, .shop = shop, .profile = q.profile, .experience = q.xp, .tiers = q.tiers, .worth = q.worth, .pos = q.pos, .mode = q.target, .bank = q.bank, .interest = q.bank, .damage = q.damage, .pops = q.pops, .earned = q.earned, .ready = m.tick +| q.ready, .sellable = q.can_sell, .terrain = .{} };
            // Initial captures can contain positions outside the proposed grid.
            if (d.surfaces.len != 0) t.terrain = m.location(t.shop, t.pos, t.id) orelse .{};
            try m.configure(&t, q.profile, true);
            try m.towers.append(alloc, t);
            try m.abilities.bind(m, &t, d.abilities);
            try m.hero_progress.created(m, &t, true);
        }
        m.refresh();
        @import("../maps/map_events.zig").ready(m);
        if (d.setup.shots.len != 0) try m.rebuild(null);
    }

    pub fn destroy(m: *Match) void {
        if (m.preview) |v| v.release();
        m.output.deinit();
        for (&m.arenas) |*arena| arena.deinit();
        m.storage.deinit();
        m.catalog.release();
        heap.destroy(m);
    }

    pub fn fork(m: *const Match) !*Match {
        const other = try heap.create(Match);
        m.catalog.retain();
        other.* = m.*;
        if (other.preview) |v| v.retain();
        other.storage = .init(heap);
        other.arenas = .{ .init(heap), .init(heap) };
        other.output = .init(heap);
        other.world = null;
        other.events = null;
        errdefer other.destroy();
        const a = other.storage.allocator();
        other.maps = try m.maps.clone(m.baseDefinition(), a);
        other.overlap = try m.overlap.clone(a);
        other.stock = try a.dupe(Stock, m.stock);
        other.discounts = try a.dupe(graph.Discount, m.discounts);
        other.bank = try m.bank.clone(a);
        other.abilities = try m.abilities.clone(a);
        other.loans = try a.dupe(@import("../economy/economy.zig").Loan, m.loans);
        other.geraldo.units = try m.geraldo.units.clone(a);
        other.towers = try m.towers.clone(a);
        other.pending_sacrifices = try m.pending_sacrifices.clone(a);
        for ([_][]Tower{ other.towers.items, other.pending_sacrifices.items }) |group| for (group) |*t| {
            t.first_bursts = try a.dupe(u32, t.first_bursts);
            t.crits = try a.dupe(u32, t.crits);
            if (t.ability_tracks) |tracks| {
                t.ability_tracks = try a.dupe(AbilityTrack, tracks);
                for (t.ability_tracks.?) |*cache| cache.order = try a.dupe(u32, cache.order);
            }
            t.track_start = try a.dupe(i64, t.track_start);
            t.weapon_order = try a.dupe(u32, t.weapon_order);
            if (t.forest) |*plant| try plant.clone(a);
            t.patterns = try deployment.clone(a, t.patterns);
            if (t.handler) |h| t.handler = try h.clone(a);
            if (t.temple.count > 0) t.resolved = try t.temple.resolve(a, &m.data().profiles[t.profile]);
        };
        if (m.world) |*source| try other.rebuild(source);
        return other;
    }

    pub fn tower(m: *const Match, id: i64) ?*Tower {
        for (m.towers.items) |*t| if (t.id == id) return t;
        return null;
    }

    pub fn modelName(m: *const Match, t: *const Tower) []const u8 {
        // MorphMutator.Mutate (15e39d0) keeps baseId and tiers but
        // installs the transformed model, including its name.
        return if (t.morph != null) "TransformedBaseMonkey" else m.profile(t).name;
    }

    pub fn profile(m: *const Match, t: *const Tower) *const graph.Profile {
        return t.resolved orelse &m.data().profiles[t.profile];
    }

    fn beginSacrifice(m: *Match, t: *Tower, p: *const graph.Profile) !void {
        // ParagonTower.Process (10833a0) calls StartSacrifice (1085370)
        // after the existing weapons get their final process turn.
        const attacks = m.data().setup.attacks;
        for (m.towers.items) |*other| {
            if (other.shop != t.shop or other.id == t.id) continue;
            try m.pending_sacrifices.append(m.storage.allocator(), other.*);
        }
        const w = if (m.world) |*world| world else return;
        // Weapon.UpdatedModel (f43470) retains the main throw's lastEmission.
        if (p.weapons.len != 0 and attacks[p.weapons[0].attack].has(.supply)) {
            for (w.data.weapons[0..w.data.firing], w.cycles[0..w.data.firing]) |prior, *cycle| {
                if (prior.owner != t.id or !prior.controller or !w.attack(prior.attack).has(.supply)) continue;
                t.ready = cycle.readyAtRate(attacks[p.weapons[0].attack].period);
                break;
            }
        }
        // DestroyChildTowersOnUpgrade (1047ec0) retires the old sentries
        // through their normal expiry path, including the death projectile.
        for (w.sentries.items) |*s| {
            if (w.data.weapons[s.slot].owner == t.id) s.expires = m.tick +| 1;
        }
    }

    pub fn configure(m: *Match, t: *Tower, next: u32, initial: bool) !void {
        if (initial) t.placed_round = m.number;
        const d = m.data();
        t.resolved = if (t.temple.count > 0) try t.temple.resolve(m.storage.allocator(), &d.profiles[next]) else null;
        const p = t.resolved orelse &d.profiles[next];
        if (p.hero != null and d.geraldo != null) m.geraldo.open(m, t, p);
        if (p.corvus) |*book| {
            if (initial or m.corvus == null) m.corvus = .init(book, t.id, t.pos, m.tick) else m.corvus.?.book = book;
        }
        const old = &d.profiles[t.profile];
        if (!initial and t.paragon != null) try m.beginSacrifice(t, p);
        if (initial or old.commerce.flagship != p.commerce.flagship) {
            t.pending_flagship = false;
            if (p.commerce.flagship < 1) for (p.weapons) |part| {
                if (d.setup.attacks[part.attack].has(.carrier)) {
                    t.pending_flagship = true;
                    break;
                }
            };
        }
        if (!initial) {
            t.weapon_order = try @import("process.zig").upgraded(m.storage.allocator(), old.weapons, p.weapons, d.setup.attacks, t.weapon_order);
            t.pending_stack = p.support.stack != null and (t.pending_stack or old.support.stack == null);
            const zones = support.newZones(p.support.buffs);
            t.pending_zones = zones & (t.pending_zones | ~support.newZones(old.support.buffs));
            const rates = support.rateZones(p.support.buffs);
            t.pending_rates = rates & (t.pending_rates | ~support.rateZones(old.support.buffs));
            t.pending_shinobi = support.shinobi(p.support.allies) and (t.pending_shinobi or !support.shinobi(old.support.allies));
            // SwitchTargetSupplierOnUpgrade.Attatched (10d04d0) selects a
            // supplier. UpdatedModel (10d08f0) only replaces the model.
            if (p.switch_to != old.switch_to and (t.paragon == null or old.switch_to == null)) {
                if (p.switch_to) |mode| t.mode = mode;
            }
            // CenterElipsePattern.Attatched (10ed500) and PursuitSetting.Attatched
            // (1106050) select the new mode only when first attached.
            // TargetDivideAndConquer and TargetZoneDefence share Attatched (1113780).
            for ([_]model.Target{ .Submerge, .Centered, .Pursuit, .DivideAndConquer, .ZoneDefense }) |mode| {
                if (std.mem.findScalar(model.Target, p.targets, mode) != null and
                    std.mem.findScalar(model.Target, old.targets, mode) == null) t.mode = mode;
            }
            // Submerge.OnUpgraded (10cc400) surfaces a newly formed Paragon.
            if (t.paragon != null and t.mode == .Submerge and std.mem.findScalar(model.Target, p.targets, .First) != null) t.mode = .First;
            // Tower.UpdatedModel (d17cb0) calls UpdateTargetType (d17460).
            // When the first selectable modes appear, prefer First even
            // when it comes last in the Primary Expertise supplier list.
            if (t.mode == null and old.targets.len == 0 and std.mem.findScalar(model.Target, p.targets, .First) != null) t.mode = .First;
        }
        if (t.mode == null or std.mem.findScalar(model.Target, p.targets, t.mode.?) == null)
            t.mode = if (p.targets.len > 0) p.targets[0] else null;
        if (!initial and old.targets.len == 0 and std.mem.eql(u8, d.shop[t.shop].name, "MonkeyVillage") and
            std.mem.findScalar(model.Target, p.targets, .First) != null) t.mode = .First;
        if (t.mode == .Wingmonkey and t.wing_order == 0) @import("../towers/air/wingmonkey.zig").join(m, t);
        if (p.reinforcements) |*q| t.defence.configure(q, t.pos);
        t.changed = m.tick;
        t.generation += 1;
        t.profile = next;
        if (!Phoenix.applies(p)) t.phoenix = null;
        if (p.tech) |cfg| @import("../powers/techbot.zig").configure(m, t, cfg);
        t.initial_lives = @floatCast(@trunc(m.lives));
        t.loss_origin = @floatCast(@trunc(@min(m.lives, d.setup.lives)));
        const previous_crits = t.crits;
        var first_bursts: []u32 = &.{};
        var crits: []u32 = &.{};
        var starts: []i64 = &.{};
        var patterns: std.ArrayList(deployment.Pattern) = .empty;
        for (p.weapons, 0..) |w, i| {
            const a = &d.setup.attacks[w.attack];
            // BurstWeaponBehavior.Initialise (f91190) loads currentCount
            // once. UpdatedModel (f91890) replaces only the model pointer.
            if (a.burst > 1) {
                if (first_bursts.len == 0) {
                    first_bursts = try m.storage.allocator().alloc(u32, p.weapons.len);
                    @memset(first_bursts, 0);
                }
                first_bursts[i] = a.burst;
                if (!initial and i < t.first_bursts.len and t.first_bursts[i] != 0 and i < old.weapons.len) {
                    const prior = d.setup.attacks[old.weapons[i].attack];
                    if (std.mem.eql(u8, a.attack_name, prior.attack_name) and std.mem.eql(u8, a.weapon_name, prior.weapon_name))
                        first_bursts[i] = t.first_bursts[i];
                }
            }
            if (a.get(.deployment)) |layout| {
                // Entity.AddBehaviorsOrUpdateModels (12735f0) only invokes
                // RandomPosition.UpdatedModel (1108b90) for changed models.
                // Reinitializing an unchanged pattern also reshuffles the RNG.
                const pattern = keep: {
                    if (!initial and i < old.weapons.len) {
                        const prior = &d.setup.attacks[old.weapons[i].attack];
                        if (prior.get(.deployment)) |previous| {
                            if ((prior.value(.sentries).len != 0) == (a.value(.sentries).len != 0) and layout.same(previous)) {
                                for (t.patterns) |existing| if (existing.slot == i) break :keep existing;
                            }
                        }
                    }
                    break :keep try deployment.Pattern.create(m, t.pos, @intCast(i), layout);
                };
                try patterns.append(m.storage.allocator(), pattern);
            }
            if (a.getPtr(.mixture)) |r| m.recipes.remember(r);
            if (i != 0 and w.starting != 0 and a.has(.supply)) {
                // Weapon.Initialise (f41500) stores a signed last emission.
                // A subsequent upgrade may change the period before the
                // first combat frame, without restarting the cooldown.
                if (starts.len == 0) {
                    starts = try m.storage.allocator().alloc(i64, p.weapons.len);
                    @memset(starts, 0);
                }
                starts[i] = @as(i64, m.tick) + w.starting - a.period;
                if (!initial and i < old.weapons.len and i < t.track_start.len and old.weapons[i].starting != 0 and
                    d.setup.attacks[old.weapons[i].attack].has(.supply) and
                    std.mem.eql(u8, a.weapon_name, d.setup.attacks[old.weapons[i].attack].weapon_name))
                    starts[i] = t.track_start[i];
            }
            if (i == 0 and w.starting != 0) t.ready = m.tick +| w.starting;
            if (a.get(.rules)) |r| if (r.critical) |critical| {
                if (crits.len == 0) {
                    crits = try m.storage.allocator().alloc(u32, p.weapons.len);
                    @memset(crits, 0);
                }
                // CritMultiplier.Initialise (f966a0) draws once. UpdatedModel
                // (f96820) replaces the model without rerolling the threshold.
                crits[i] = if (!initial and i < previous_crits.len and previous_crits[i] != 0 and
                    i < old.weapons.len and std.mem.eql(u8, a.weapon_name, d.setup.attacks[old.weapons[i].attack].weapon_name))
                    previous_crits[i]
                else
                    m.rng.between(critical.lower, critical.upper + 1);
            };
            if (a.value(.turn) != 0 and t.pointer.point == null) {
                t.pointer.point = m.cursor orelse .{};
                if (t.mode == .TargetSelectedPoint) {
                    const path = d.setup.paths[d.split.lanes[0]];
                    const cache = m.catalog.caches[d.split.lanes[0]];
                    const distance = @min(path.length, path.spawn + 40);
                    t.pointer.point = if (cache.count > 0) cache.sample(distance) else path.point(cache, distance);
                }
            }
        }
        t.ability_tracks = null;
        t.first_bursts = first_bursts;
        t.crits = crits;
        t.track_start = starts;
        t.patterns = patterns.items;
        if (p.forest) |spec| {
            if (t.forest) |*plant| {
                if (old.forest) |prior| {
                    plant.zones_after_growth = plant.zones_after_growth or @import("../towers/forest.zig").changed(prior, spec, &d.setup);
                }
            } else t.forest = try @import("../towers/forest.zig").plant(spec, m, t.pos, p.range);
        }
        if (p.handler) |*cfg| try handler.State.configure(m, t, cfg);
    }

    pub fn refresh(m: *Match) void {
        while (true) {
            if (m.primordial) |s| if (m.tower(s.owner) == null) {
                m.primordial = null;
            };
            support.resolve(m);
            if (m.data().setup.encounters.len != 0) @import("../boss/towers.zig").refresh(m);
            handler.refresh(m);
            m.team.refresh(m);
            m.abilities.refresh(m);
            var melt: ?i64 = null;
            var changed = false;
            for (m.towers.items) |*t| {
                if (t.trip != null) @import("../towers/air/door_gunner.zig").refresh(m, t);
                if (t.passenger) continue;
                if (m.profile(t).terrain_height and !t.terrain.dependent) {
                    const z = m.data().setup.terrain.elevation(t.pos);
                    if (t.terrain.height != z) changed = true;
                    t.terrain.height = z;
                }
                if (!t.terrain.dependent and !(m.pools and m.data().shop[t.shop].water and !t.terrain.water)) continue;
                // Map.RemoveTowersOnArea (129d210) sells occupants by area ID
                // when their host is removed, even over otherwise legal land.
                if (t.terrain.platform) |host| if (m.tower(host) == null) {
                    melt = t.id;
                    break;
                };
                const loc = m.location(t.shop, t.pos, t.id) orelse {
                    if (!t.terrain.dependent) continue;
                    melt = t.id;
                    break;
                };
                if (t.terrain.water != loc.water or t.terrain.height != loc.height or t.terrain.range_bonus != loc.range_bonus or t.terrain.scale != loc.scale) changed = true;
                t.terrain = loc;
            }
            if (melt) |id| m.remove(id, true) else if (!changed) break;
        }
        m.dirty = true;
    }

    pub fn price(m: *const Match, shop: u32, pos: Vec) f32 {
        const item = m.data().shop[shop];
        if (m.stock[shop].free > 0) return 0;
        var discount = support.discount(m, pos, 0, -1, shop, .{ 0, 0, 0 });
        if (discount == 0 and m.discounts.len == 0) return if (item.free > 0) item.paid else item.price;
        var flat: f32 = 0;
        for (m.discounts) |q| if (q.charges != 0 and q.targets & (@as(u64, 1) << @intCast(shop)) != 0) {
            discount += q.multiplier;
            flat += q.subtraction;
        };
        return @max(0, model.roundEven((item.paid - flat) * (1 - discount) / 5) * 5);
    }

    // Tower.CanTargetCamo (d09410) queries the Village's own behavior
    // even before its visibility zone has applied to neighboring towers.
    pub fn canTargetCamo(m: *const Match, t: *const Tower) bool {
        if (t.temple.count != 0) {
            for (m.profile(t).weapons) |part| {
                const a = m.data().setup.attacks[part.attack];
                if (a.sees_camo or a.airborne) return true;
            }
        }
        // Tower.CanTargetCamo (d09410) returns true when there are no
        // FilterInvisible dependants, including unarmed power towers.
        if (m.data().shop[t.shop].category == 64 and m.profile(t).weapons.len == 0) return true;
        if (!std.mem.eql(u8, m.data().shop[t.shop].name, "MonkeyVillage")) {
            // Tower.CanTargetCamo (d09410) examines filters on every
            // dependent attack. Reporting a secondary attack's visibility
            // here must not give the primary weapon the same detection.
            for (m.abilities.slots.items) |s| {
                if (s.owner != t.id) continue;
                const run = s.run orelse continue;
                for (run.attack.group) |part| if (run.attack.once and m.data().setup.attacks[part.attack].sees_camo) return true;
            }
            // Tower.CanTargetCamo (d09410) checks the attack filter.
            // Archmage's Shimmer sees camo without granting detection.
            return t.camo or (t.morph == null and m.profile(t).secondary_camo and !(t.tiers[0] == 5 and std.mem.eql(u8, m.data().shop[t.shop].name, "WizardMonkey")));
        }
        for (m.profile(t).support.buffs) |buff| if (buff.kind == .visibility) return true;
        return false;
    }

    pub fn effectiveRange(m: *const Match, t: *const Tower) f32 {
        return if (m.world) |*w| m.recipes.range(w, t, m.profile(t).range) else t.range;
    }

    pub const Footprint = struct { shape: place.Shape, pos: Vec };

    fn footprint(m: *const Match, t: *const Tower, exclude: i64) ?Footprint {
        const shape = m.data().shop[t.shop].shape;
        if (t.id == exclude or shape.nonblocking or (t.lifted and t.resume_at == 0)) return null;
        return .{ .shape = shape.scaled(t.terrain.scale), .pos = t.pos };
    }

    // A static shop grid can test one compact list for the entire view.
    // Moving airlifts, pending map powers and subtowers need live queries.
    pub fn gridFootprints(m: *const Match, alloc: std.mem.Allocator) !?[]const Footprint {
        if (m.maps.power.due != none or m.geraldo.units.items.len != 0 or m.abilities.children.items.len != 0) return null;
        const items = try alloc.alloc(Footprint, m.towers.items.len);
        var n: usize = 0;
        for (m.towers.items) |*t| {
            if (t.trip != null) return null;
            items[n] = m.footprint(t, -1) orelse continue;
            n += 1;
        }
        return items[0..n];
    }

    pub fn occupied(m: *const Match, shop: u32, pos: Vec, exclude: i64) bool {
        const items = m.data().shop;
        if (redeploy.reserved(m, items[shop].shape, pos, exclude)) return true;
        if (m.maps.power.due != none and @import("../maps/map_towers.zig").reserves(&m.maps.power, m, items[shop].shape, pos)) return true;
        if (@import("../towers/subtower.zig").occupied(m, items[shop].shape, pos)) return true;
        for (m.towers.items) |*t| {
            const other = m.footprint(t, exclude) orelse continue;
            if (items[shop].shape.overlaps(pos, other.shape, other.pos)) return true;
        }
        return false;
    }

    pub fn dynamicTerrain(m: *const Match) bool {
        return m.ice or m.pools or m.platforms or m.maps.dynamic();
    }

    const Deck = struct { surface: *const place.Platform, host: i64, pos: Vec, height: f32 };

    // AddMakeshiftArea.CreatePlaceableAreaModel (100a850) translates the
    // polygon by its owner's position and takes Z relative to the owner.
    fn deckAt(m: *const Match, pos: Vec, exclude: i64) ?Deck {
        if (!m.platforms) return null;
        var result: ?Deck = null;
        for (m.towers.items) |*host| {
            if (host.id == exclude) continue;
            for (m.profile(host).platforms) |*platform| {
                const height = host.terrain.height + platform.height;
                if (result != null and result.?.height > height) continue;
                const local = pos.sub(host.pos);
                if (platform.local.inside(local)) result = .{ .host = host.id, .pos = local, .height = height, .surface = platform };
            }
        }
        if (result != null and result.?.height < m.data().setup.terrain.elevation(pos)) return null;
        return result;
    }

    pub fn location(m: *const Match, shop: u32, pos: Vec, exclude: i64) ?place.Location {
        const d = m.data();
        if (shop >= d.shop.len) return null;
        const item = d.shop[shop];
        if (m.deckAt(pos, exclude)) |deck| {
            const surface = deck.surface;
            const shape = item.shape.scaled(surface.scale);
            if (@abs(pos.x) > 150 - shape.radius or @abs(pos.y) > 116 - shape.radius) return null;
            if (redeploy.reserved(m, shape, pos, exclude)) return null;
            if (!surface.shallow and !(if (surface.water) item.water else item.land)) return null;
            if (!surface.accepts(shop, shape, deck.pos)) return null;
            for (m.towers.items) |*other| {
                if (other.id == exclude or other.passenger or deck.surface.separate and @abs(other.terrain.height - deck.height) >= 5) continue;
                const other_shape = d.shop[other.shop].shape;
                if (!other_shape.nonblocking and shape.overlaps(pos, other_shape.scaled(other.terrain.scale), other.pos)) return null;
            }
            return .{
                .height = deck.height,
                .water = surface.water or (surface.shallow and item.water),
                .host = deck.host,
                .platform = if (surface.sell) deck.host else null,
                .dependent = true,
                .range_bonus = if (item.water) surface.water_range else if (item.land) surface.land_range else 0,
                .scale = surface.scale,
                .coating = surface.coating,
            };
        }
        if (m.occupied(shop, pos, exclude)) return null;
        return place.location(d.setup.terrain.areas, d.surfaces, shop, item.shape, item.sites, pos, .{
            .ice = if (item.land) support.frozen(m, pos) else null,
            .water = if (item.water) support.pool(m, pos, exclude) else null,
        });
    }

    pub fn canBuy(m: *const Match, shop: u32, pos: Vec) !place.Location {
        const d = m.data();
        if (shop >= d.shop.len or !d.shop[shop].available or m.stock[shop].remaining == 0 or m.towers.items.len >= graph.max_towers) return error.UnavailableTower;
        if (m.price(shop, pos) > m.cash) return error.InsufficientCash;
        return m.location(shop, pos, -1) orelse error.InvalidPlacement;
    }

    fn purchase(m: *Match, shop: u32, pos: Vec) !void {
        const loc = try m.canBuy(shop, pos);
        return m.deploy(shop, pos, loc, m.price(shop, pos), true);
    }

    pub fn placePower(m: *Match, shop: u32, pos: Vec, loc: place.Location) !void {
        if (shop >= m.data().shop.len or m.data().shop[shop].category != 64 or m.towers.items.len >= graph.max_towers) return error.UnavailableTower;
        return m.deploy(shop, pos, loc, 0, false);
    }

    fn deploy(m: *Match, shop: u32, pos: Vec, loc: place.Location, cost: f32, paid: bool) !void {
        const d = m.data();
        const item = d.shop[shop];
        var id = m.next_id;
        while (m.tower(id) != null) id += 1;
        var t = Tower{ .id = id, .mid_round = m.active and m.frame != 0, .shop = shop, .profile = item.base, .pos = pos, .terrain = loc, .worth = cost, .ready = m.tick, .sellable = !d.no_sell };
        try m.towers.ensureUnusedCapacity(m.storage.allocator(), 1);
        try m.configure(&t, item.base, true);
        t.pending_zones = support.newZones(m.profile(&t).support.buffs);
        t.pending_rates = support.rateZones(m.profile(&t).support.buffs);
        t.pending_shinobi = support.shinobi(m.profile(&t).support.allies);
        t.pending_stack = m.profile(&t).support.stack != null;
        t.awaiting_zones = m.has_buffs or m.has_stacks;
        if (d.profiles[item.base].hero) |h| t.tiers[0] = h.level;
        m.towers.appendAssumeCapacity(t);
        try m.abilities.bind(m, &t, &.{});
        try m.hero_progress.created(m, &m.towers.items[m.towers.items.len - 1], false);
        m.cash -= cost;
        m.next_id = id + 1;
        if (paid) {
            const stock = &m.stock[shop];
            if (stock.free > 0) {
                stock.free -= 1;
                if (item.exclusive != none) m.stock[item.exclusive].free = 0;
            } else for (m.discounts) |*q| {
                if (q.charges > 0 and q.targets & (@as(u64, 1) << @intCast(shop)) != 0) q.charges -= 1;
            }
            if (stock.remaining) |*n| n.* -= 1;
        }
        if (m.maps.events.len != 0) @import("../maps/map_events.zig").notify(m, .{ .kind = .tower, .id = t.id, .number = m.number });
        m.refresh();
    }

    // TowerInventory.IsPathTierLocked (12ea5c0) applies the knowledge-adjusted
    // per-path limit. SilasIceMonkeyUpgradeLock (10c0980) permits one extra
    // copy across the three paths, without locking an unowned fifth tier.
    pub fn tierAllowed(m: *const Match, shop: u32, path: u32) bool {
        var counts: [3]u32 = @splat(0);
        var extra = false;
        for (m.towers.items) |*t| {
            if (t.shop == shop) {
                if (t.temple.vengeful and path != 0) return false;
                for (t.tiers, 0..) |n, i| if (n == 5) {
                    counts[i] += 1;
                };
            } else if (m.profile(t).support.winter) |q| {
                if (q.ice == shop and q.extra) extra = true;
            }
        }
        if (extra) return counts[path] == 0 or @max(counts[0], counts[1], counts[2]) < 2;
        return counts[path] < m.data().shop[shop].fifth[path];
    }

    pub fn upgradeOffer(m: *const Match, t: *const Tower, path: u32) ?graph.Upgrade {
        const p = m.profile(t);
        if (t.lifted or p.hero != null) return null;
        if (t.morph) |q| if (!q.allowUpgrade) return null;
        var edge = p.offer(path) orelse return null;
        if (!handler.allowed(m, t, path)) return null;
        const tier = t.tiers[path] + 1;
        if (t.cape and tier > m.data().geraldo.?.cape.limit[path]) return null;
        if (tier == 5 and !m.tierAllowed(t.shop, path)) return null;
        var tiers = t.tiers;
        tiers[path] = tier;
        const discount = support.discount(m, t.pos, tier, t.id, t.shop, tiers) + m.team.discount(m, t);
        const additive = m.team.additive(m, t, path);
        if (p.support.absorb) |q| if (q.path == path) {
            var count: u32 = 0;
            for (m.towers.items) |*item| if (support.absorbs(t, item, q.shop, t.range)) {
                count += 1;
            };
            if (count == 0) return null;
            edge.cost = model.roundEven((@as(f32, @floatFromInt(count)) * q.amount) * (1 - discount) / 5) * 5;
            return edge;
        };
        if (tier <= t.free_tier) edge.cost = 0 else if (discount != 0 or additive != 0)
            edge.cost = @max(0, model.roundEven((edge.base + additive) * (1 - discount) / 5) * 5);
        return edge;
    }

    fn upgrade(m: *Match, t: *Tower, path: u32) !void {
        const u = m.upgradeOffer(t, path) orelse return error.UnavailableUpgrade;
        if (u.cost > m.cash) return error.InsufficientCash;
        var sacrificed: [graph.max_towers]i64 = undefined;
        const count = if (m.data().profiles[u.next].temple) |*spec|
            try t.temple.upgrade(m, t, spec, &sacrificed)
        else
            0;
        const next = &m.data().profiles[u.next];
        if (next.collect_trap and !m.profile(t).collect_trap) try @import("../towers/trap.zig").upgrade(m, t);
        try m.configure(t, u.next, false);
        if (m.team.additive(m, t, path) != 0) m.team.birds_used += 1;
        t.worth += u.cost;
        t.tiers[path] += 1;
        // RotateToDefaultPositionTower.OnUpgraded (10b88d0) counts
        // only the path which caused this transition.
        if (next.reset_angle) |tier| if (tier == 0 or t.tiers[path] == tier) {
            t.pointer.angle = 0;
            t.pointer.velocity = 0;
        };
        const threshold = next.clear_turbo[path];
        if (threshold >= 0 and t.tiers[path] >= threshold) m.abilities.stopTurbo(t.id);
        try m.abilities.bind(m, t, &.{});
        m.cash -= u.cost;
        if (path == 1 and t.tiers[1] == 3 and m.data().powers.len != 0) try @import("../economy/farmer.zig").upgrade(m, t);
        if (m.profile(t).support.opolis) |spec| if (t.crates == null) {
            m.absorbFarms(t, spec);
        };
        const upgraded = t.id;
        if (m.maps.events.len != 0) @import("../maps/map_events.zig").notify(m, .{ .kind = .tower, .id = upgraded, .number = m.number });
        if (count != 0 and m.data().maps.power != null) try @import("../maps/map_towers.zig").temple(m, t, sacrificed[0..count]);
        for (sacrificed[0..count]) |id| m.remove(id, false);
        m.refresh();
        if (m.tower(upgraded)) |current| @import("../towers/heroes/adora.zig").upgraded(m, current);
    }

    // Monkeyopolis.Process (10769f0) adds whole dollars from each farm
    // to worth, then uses completed value thresholds for the crates.
    fn absorbFarms(m: *Match, t: *Tower, spec: support.Opolis) void {
        const reach = @max(t.range, m.profile(t).range);
        const owner = t.id;
        var worth: u64 = 0;
        var ids: [graph.max_towers]i64 = undefined;
        var count: usize = 0;
        for (m.towers.items) |*other| {
            if (t == other or !support.absorbs(t, other, spec.shop, reach)) continue;
            ids[count] = other.id;
            count += 1;
            const value = @trunc(other.worth);
            t.worth += value;
            worth += @intFromFloat(value);
        }
        for (ids[0..count]) |id| m.remove(id, false);
        const levels: f32 = @floatFromInt(@max(1, worth / spec.threshold));
        m.tower(owner).?.crates = .{ .count = spec.count, .value = (levels * spec.value + spec.base) / @as(f32, @floatFromInt(spec.count)) };
    }

    pub fn receive(m: *Match, amount: f64) void {
        if (m.loans.len == 0) {
            m.cash += amount;
            return;
        }
        var economy = @import("../economy/economy.zig").Economy{ .loans = m.loans, .balances = &.{} };
        m.cash += economy.transform(amount);
        m.loans = economy.loans;
    }

    pub fn depositAmount(m: *const Match, t: *const Tower) ?f32 {
        const farm = m.profile(t).farm orelse return null;
        const bank = m.data().setup.economy.farms[farm].bank orelse return null;
        if (bank.deposit <= 0) return null;
        return bank.available(t.bank, m.cash);
    }

    fn deposit(m: *Match, t: *Tower) !void {
        const amount = m.depositAmount(t) orelse return @import("../towers/scrapper.zig").deposit(m, t);
        if (amount == 0) return error.DepositUnavailable;
        const bank = m.data().setup.economy.farms[m.profile(t).farm.?].bank.?;
        const balance = @min(bank.capacity, t.bank + amount);
        m.cash -= amount;
        t.deposited += balance - t.bank;
        t.bank = balance;
        // Player deposits enter the interest basis after PayInterest.
        m.dirty = true;
    }

    // Bank.Collect separates the return of principal from cash earned. IMF
    // collection can round differently for each credit.
    fn collectBank(m: *Match, t: *Tower) void {
        const gain = t.bank - t.deposited;
        t.earned += gain;
        m.receive(t.deposited);
        m.receive(gain);
        t.bank = 0;
        t.interest = 0;
        t.deposited = 0;
        m.dirty = true;
    }

    pub fn remove(m: *Match, id: i64, refund: bool) void {
        // DoorGunner.EndPickup (115ec00) sells a carried tower if the
        // carrier is destroyed. Remove it before taking any roster index.
        if (m.tower(id)) |carrier| if (@import("../towers/air/door_gunner.zig").cargo(m, carrier)) |held| {
            m.remove(held.id, true);
        };
        for (m.towers.items, 0..) |t, i| if (t.id == id) {
            if (refund) m.receive(t.sale(m.data().sell));
            if (t.bank != 0) m.collectBank(&m.towers.items[i]);
            for (m.abilities.slots.items) |*slot| if (slot.owner == id and slot.effect(.scrapCash) != null) {
                activate.scrapCash(m, &m.towers.items[i]);
                break;
            };
            for (m.towers.items) |*dst| if (dst.magazine) |mag| {
                if (mag.source == id) dst.magazine = null;
            };
            if (m.corvus != null and m.corvus.?.id == id) m.corvus = null;
            m.hero_progress.removed(m.profile(&t));
            m.geraldo.remove(id);
            if (m.powers.links != 0) @import("../powers/techbot.zig").remove(m, id);
            if (m.data().powers.len != 0) for (m.towers.items) |*source| {
                if (source.farm_link == id) source.farm_link = -1;
            };
            redeploy.cancel(m, id);
            m.abilities.remove(id);
            if (t.handler != null) handler.release(m, t.id);
            if (m.world) |*w| for (w.data.allies) |*ally| ally.state.removeSource(id);
            if (m.stock[t.shop].remaining) |*n| n.* += 1;
            _ = m.towers.orderedRemove(i);
            break;
        };
    }

    pub fn canFocus(m: *const Match, t: *const Tower) bool {
        const p = m.profile(t);
        if (p.sky) |cfg| return cfg.focus != null;
        return p.weapons.len != 0 and m.data().setup.attacks[p.weapons[0].attack].value(.other) != model.none;
    }

    pub const Aim = enum { pointer, totem, grave, waypoints };

    // Grave input also selects a path segment from the bound launchers.
    pub fn aimKind(m: *const Match, t: *const Tower, q: Action) !Aim {
        const p = m.profile(t);
        if (p.support.aim_totem or p.aim_ability) {
            if (q.points != 1 or q.pos.sub(t.pos).len2() > t.range * t.range) return error.InvalidTarget;
            return .totem;
        }
        if (p.support.grave) {
            if (q.points != 1) return error.InvalidGraveTarget;
            return .grave;
        }
        if (p.aircraft) |cfg| {
            if (cfg.jet != null and (t.pursuit or @abs(q.pos.x) > 150 or @abs(q.pos.y) > 116)) return error.InvalidTarget;
            const n: u32 = if (cfg.jet != null) 1 else switch (t.mode orelse return error.InvalidTarget) {
                .PatrolPoints => 2,
                .LockInPlace, .Centered => 1,
                else => return error.InvalidTarget,
            };
            if (q.points != n or !std.math.isFinite(q.second.x) or !std.math.isFinite(q.second.y)) return error.InvalidTarget;
            if (cfg.lock and (q.pos.sub(t.pos).len2() > t.range * t.range or (n == 2 and q.second.sub(t.pos).len2() > t.range * t.range))) return error.OutsideRange;
            return .waypoints;
        }
        if (q.points != 1 or (t.mode != .TargetSelectedPoint and t.mode != .Locked)) return error.InvalidTarget;
        return .pointer;
    }

    pub fn apply(m: *Match, q: Action) !void {
        if (m.phase != .playing) return error.GameOver;
        if (!std.math.isFinite(q.pos.x) or !std.math.isFinite(q.pos.y)) return error.InvalidPoint;
        const op = std.enums.fromInt(Op, q.op) orelse return error.UnknownCommand;
        switch (op) {
            .start => return m.start(),
            .collect => if (q.id == -1) {
                var found = false;
                for (m.towers.items) |*other| {
                    const index = m.profile(other).farm orelse continue;
                    if (other.lifted or m.data().setup.economy.farms[index].bank == null) continue;
                    found = true;
                    m.collectBank(other);
                }
                if (!found) return error.NoBank;
                m.dirty = true;
                return;
            },
            .remove, .gizmo => return @import("../maps/maps.zig").apply(m, op, q.id),
            .ability => return activate.use(m, q),
            .item => return m.geraldo.buy(m, q.path, q.pos),
            .power => return @import("../powers/power_inventory.zig").use(m, q),
            .link => return @import("../powers/techbot.zig").link(m, q),
            .ambush => return @import("../powers/techbot.zig").ambush(m, q),
            .sell => if (try m.geraldo.sell(m, q.id)) return,
            .spell => return @import("../towers/heroes/corvus.zig").cast(m, q.path),
            .place => return m.purchase(q.shop, q.pos),
            .cursor => {
                m.cursor = q.pos;
                if (m.world) |*w| {
                    w.cursor_active = true;
                    w.data.pointer = q.pos;
                    w.data.economy.cursor = q.pos;
                }
                return;
            },
            else => {},
        }
        const t = m.tower(q.id) orelse return error.UnknownTower;
        if (t.lifted) return error.TowerInTransit;
        switch (op) {
            .level => try hero.purchase(m, t),
            .upgrade => try m.upgrade(t, q.path),
            .paragon => try @import("../towers/paragon.zig").purchase(m, t, if (q.path == none) 0 else q.path),
            .merge, .pet => try handler.command(m, t, q, op == .merge),
            .toggle => {
                if (m.profile(t).tech) |cfg| if (cfg.manual) {
                    t.techbot.?.manual = !t.techbot.?.manual;
                    return;
                };
                if (m.profile(t).aircraft) |cfg| if (cfg.jet != null) {
                    if (@import("../towers/grants.zig").find(m, t.id, .flight) != null) return error.AbilityUnavailable;
                    t.pursuit = !t.pursuit;
                    if (!t.pursuit) {
                        if (t.point_count == 0) t.waypoints[0] = t.pos;
                        t.point_count = 1;
                        t.guidance +%= 1;
                    }
                    m.dirty = true;
                    return;
                };
                if (m.profile(t).magus != null) {
                    try m.ensureBound();
                    return m.world.?.magus.?.toggle();
                }
                try m.abilities.toggle(t.id);
            },
            .deposit => try m.deposit(t),
            .marked => {
                if (!m.mark_priority or !m.profile(t).marks) return error.NoMarkPriority;
                t.prefer_marked = !t.prefer_marked;
                m.dirty = true;
            },
            .focus => {
                if (!m.canFocus(t)) return error.MissingStance;
                t.focus = !t.focus;
                m.refresh();
            },
            .target => {
                const modes = t.modesFor(m.profile(t));
                if (modes.len < 2) return error.NoAlternativeTarget;
                const i = std.mem.findScalar(model.Target, modes, t.mode orelse return error.InvalidTarget) orelse return error.InvalidTarget;
                t.mode = modes[(i + if (q.previous != 0) modes.len - 1 else @as(usize, 1)) % modes.len];
                if (t.mode == .Wingmonkey) @import("../towers/air/wingmonkey.zig").join(m, t);
                t.point_count = 0;
                t.guidance +%= 1;
                if (t.mode == .LockInPlace) {
                    t.waypoints[0] = t.pos;
                    if (m.world) |*w| {
                        for (w.data.weapons) |slot| if (slot.owner == t.id and slot.slot == 0 and slot.air != none) {
                            t.waypoints[0] = w.aircraft[slot.air].pos;
                            break;
                        };
                    }
                    t.point_count = 1;
                }
                if (t.mode == .Locked) t.pointer.point = m.cursor orelse .{};
                m.refresh();
            },
            .sell => {
                if (!@import("../boss/towers.zig").canSell(m, t)) return error.SellingDisabled;
                m.remove(q.id, true);
                m.refresh();
            },
            .aim => switch (try m.aimKind(t, q)) {
                .totem, .pointer => {
                    t.pointer.point = q.pos;
                    if (!m.profile(t).support.aim_totem or m.profile(t).aim_ability) m.dirty = true;
                },
                .grave => {
                    try m.ensureBound();
                    const w = &m.world.?;
                    for (w.data.graves) |*g| if (g.owner == t.id) return @import("../towers/necro.zig").aim(g, w, q.pos);
                    return error.MissingLauncher;
                },
                .waypoints => {
                    t.waypoints = .{ q.pos, q.second };
                    t.point_count = q.points;
                    t.guidance +%= 1;
                    m.dirty = true;
                    if (m.profile(t).aircraft.?.jet != null) try m.ensureBound();
                },
            },
            .collect => {
                const index = m.profile(t).farm orelse return error.NoBank;
                if (m.data().setup.economy.farms[index].bank == null) return error.NoBank;
                m.collectBank(t);
            },
            else => return error.UnsupportedCommand,
        }
    }

    fn bindTracks(m: *Match, world: *World) !void {
        const a = m.storage.allocator();
        for (m.towers.items) |*t| {
            if (t.ability_tracks != null) continue;
            var tracks: std.ArrayList(AbilityTrack) = .empty;
            for (m.profile(t).abilities) |ability| {
                for (ability.effects) |*effect| if (effect.* == .totem) {
                    try tracks.append(a, try .totem(a, world, t.pos, t.range));
                } else if (effect.* == .attack) {
                    for (effect.attack.group, 0..) |part, i| {
                        if (part.mode != .Track or !@import("../towers/supply.zig").abilitySupplier(world.attack(part.attack))) continue;
                        try tracks.append(a, try .create(a, world, &effect.attack, i, t.pos, t.terrain.height));
                    }
                };
            }
            t.ability_tracks = tracks.items;
        }
        for (m.abilities.slots.items) |slot| {
            const run = slot.run orelse continue;
            const t = m.tower(slot.owner) orelse continue;
            for (t.ability_tracks orelse continue) |cache| {
                if (cache.spec != run.attack or (!cache.shuffled and slot.spec.interval == 0)) continue;
                for (world.data.weapons[0..world.data.early], 0..) |w, i| {
                    if (w.owner != t.id or w.slot != run.key + cache.index) continue;
                    const state = &world.cycles[i].dispenser;
                    if (state.order == null) state.* = .{ .order = cache.order, .next = cache.next, .reach = world.attack(w.attack).reach };
                }
            }
        }
    }

    pub fn roundTracks(m: *const Match, w: *World) !void {
        for ([_][]const Tower{ m.pending_sacrifices.items, m.towers.items }) |group| for (group) |t| {
            for (t.ability_tracks orelse continue) |*cache| try cache.roundSet(w, t.pos, t.terrain.height);
        };
    }

    pub fn prepareTracks(m: *const Match, w: *World, owner: i64) void {
        const t = m.tower(owner) orelse return;
        for (t.ability_tracks orelse return) |*cache| cache.process(w);
    }

    fn rebuild(m: *Match, source: ?*const World) !void {
        const next = m.current ^ 1;
        _ = m.arenas[next].reset(.retain_capacity);
        // Weapons run in creation order. Build a temporary roster so a
        // same-tick purchase cannot displace pending owners or reorder fire.
        const live = m.towers;
        if (m.pending_sacrifices.items.len != 0) {
            const a = m.arenas[next].allocator();
            var roster = try live.clone(a);
            try roster.appendSlice(a, m.pending_sacrifices.items);
            std.mem.sort(Tower, roster.items, {}, struct {
                fn older(_: void, x: Tower, y: Tower) bool {
                    return x.id < y.id;
                }
            }.older);
            m.towers = roster;
        }
        defer {
            if (m.pending_sacrifices.items.len != 0) {
                for (live.items) |*t| t.* = m.tower(t.id).?.*;
                m.towers = live;
            }
        }
        var result = try bind.build(m, m.arenas[next].allocator(), source);
        try m.bindTracks(&result);
        // CritMultiplier.UpdatedModel (f96820) replaces only the model.
        // Rebinding an upgraded weapon must keep both live counters.
        if (source) |old| {
            for (result.data.weapons[0..result.data.firing], result.cycles[0..result.data.firing]) |slot, *cycle| {
                const supplier = slot.controller and result.attack(slot.attack).has(.supply) and slot.not_before > m.tick;
                if (cycle.timing.next_critical == 0 and !supplier) continue;
                for (old.data.weapons[0..old.data.firing], old.cycles[0..old.data.firing]) |prior, previous| {
                    if (prior.owner != slot.owner or prior.slot != slot.slot or prior.generation == slot.generation) continue;
                    // TrackTargetSupplier.ThrowCacheUpdated (1134800)
                    // discards the permutation but keeps currentPoint.
                    if (supplier and old.attack(prior.attack).has(.supply)) {
                        cycle.dispenser.next = previous.dispenser.next;
                        break;
                    }
                    if (previous.timing.next_critical == 0 or !std.mem.eql(u8, old.attack(prior.attack).weapon_name, result.attack(slot.attack).weapon_name)) continue;
                    cycle.timing.attempts = previous.timing.attempts;
                    cycle.timing.next_critical = previous.timing.next_critical;
                    break;
                }
            }
        }
        m.current = next;
        m.world = result;
        m.dirty = false;
        m.ready_for_round = false;
        m.maps.reroute = false;
    }

    pub fn ensureBound(m: *Match) !void {
        if (m.dirty or m.world == null) try m.rebuild(if (m.world) |*world| world else null);
    }

    pub fn start(m: *Match) !void {
        if (m.active) return error.RoundActive;
        const d = m.data();
        if (m.number - d.start >= d.rounds.len) return error.PreviewExhausted;
        if (std.mem.eql(u8, d.mode, "Apopalypse")) {
            m.overlap.last = d.start + @as(u32, @intCast(d.rounds.len)) - 1;
            try m.overlap.push(m.storage.allocator(), m.number);
        }
        try m.beginWave();
    }

    pub fn spawning(m: *const Match) u32 {
        return if (m.overlap.spawned == 0) m.number else m.overlap.spawned;
    }

    fn beginWave(m: *Match) !void {
        const d = m.data();
        m.powers.start();
        for ([_][]Tower{ m.towers.items, m.pending_sacrifices.items }) |group| for (group) |*t| {
            t.defence.level = 0;
            if (m.profile(t).support.opening) |q| {
                t.opening_rate = q.factor;
                t.opening_end = m.tick +| q.duration +| @as(u32, @intFromBool(m.frame != 0));
            }
        };
        for (m.abilities.slots.items) |*s| s.timer.uses_round = 0;
        if (m.maps.events.len != 0) @import("../maps/map_events.zig").notify(m, .{ .kind = .start, .number = m.spawning() });
        // BossBloonManager.OnRoundStart (128a7e0) emits before the first tick.
        const calendar = @import("../boss/calendar.zig");
        const boss = calendar.stageAt(d.setup.boss_stages, m.spawning());
        if (boss) |stage| calendar.signal(m, stage);
        m.ready_for_round = true;
        m.dirty = true;
        errdefer m.ready_for_round = false;
        try m.ensureBound();
        m.active = true;
        m.world.?.active = true;
        if (boss) |stage| try calendar.start(m, stage);
        if (m.maps.events.len != 0) @import("../maps/map_events.zig").schedule(m);
        if (d.recharge > 0 and !m.leaked) {
            const regular: f32 = @floatCast(m.shield - m.extra_shield);
            m.shield = m.extra_shield + @as(f64, @min(d.max_shield, regular + d.recharge));
        }
        m.world.?.shield = m.shield;
        m.leaked = false;
        m.world.?.leaked = false;
    }

    pub fn harvest(m: *Match, w: *World) !void {
        m.tick = w.tick;
        m.frame = w.frame;
        m.cash = w.cash;
        const before_lives = m.lives;
        m.lives = w.lives;
        if (m.lives < before_lives and m.maps.events.len != 0) @import("../maps/map_events.zig").notify(m, .{ .kind = .lives, .number = m.number, .before = before_lives });
        m.shield = w.shield;
        m.extra_shield = w.extra_shield;
        m.rng = w.rng;
        m.clock = w.clock;
        const wrath_changed = (m.primordial == null) != (w.primordial == null);
        m.primordial = w.primordial;
        m.corvus = w.corvus;
        if (w.rabbit) |r| if (m.geraldo.find(r.id)) |u| {
            u.pos = r.pos;
            u.height = w.data.terrain.elevation(u.pos);
        };
        for (w.idols) |zone| if (m.geraldo.find(zone.owner)) |u| {
            u.counter = zone.index;
        };
        m.leaked = w.leaked;
        m.next_bloon = w.next_bloon;
        m.next_shot = w.next_shot;
        m.frames_fired += w.fire_count;
        w.fire_count = 0;
        // Binding groups weapon slots by owner. A secondary can reuse the
        // previous lookup; sold owners still have credit-only slots.
        var owner: ?*Tower = null;
        for (w.economy.increases) |*bonus| {
            const source = m.tower(bonus.source.owner) orelse continue;
            source.earned = bonus.source.earned;
        }
        for (w.cycles, w.data.weapons) |*cycle, slot| {
            if (owner == null or owner.?.id != slot.owner) owner = m.tower(slot.owner);
            const t = owner orelse continue;
            if (slot.activation != null and cycle.dispenser.order != null) {
                for (m.abilities.slots.items) |ability| {
                    const run = ability.run orelse continue;
                    if (ability.owner != t.id) continue;
                    for (t.ability_tracks orelse continue) |*cache| {
                        if (cache.spec == run.attack and slot.slot == run.key + cache.index) cache.next = cycle.dispenser.next;
                    }
                }
            }
            if (Phoenix.owns(slot) and slot.air != none and Phoenix.applies(m.profile(t))) {
                const pos = w.aircraft[slot.air].pos;
                if (t.phoenix == null) t.phoenix = .{ .pos = pos, .target = if (t.tiers[2] >= 2) null else slot.mode };
                const child = &t.phoenix.?;
                child.pos = pos;
                child.damage += cycle.damage;
                child.pops += cycle.pops;
                child.earned += cycle.earned;
            }
            if (slot.air != none or slot.orbit != null) if (Phoenix.find(m, Phoenix.weaponOwner(slot, w.data.aircraft))) |live| {
                const child = &live.phoenix.?;
                child.pos = if (slot.orbit) |o| slot.pos.add(o.offset).add(cycle.orbit.scaled(o.radius)) else w.aircraft[slot.air].pos;
                child.damage += cycle.damage;
                child.pops += cycle.pops;
                child.earned += cycle.earned;
            };
            if (cycle.plane) |plane| {
                plane.damage += cycle.damage;
                plane.pops += cycle.pops;
            }
            if (t.handler) |h| {
                const pets = m.profile(t).handler.?.pets;
                if (slot.generation == t.generation and slot.slot < pets.len) {
                    const pet = &h.pets[pets[slot.slot].path].?;
                    pet.deployed = true;
                    // GyrfalconPattern.DamageBloon (10f49e0) uses parentTower.
                    if (cycle.bird == null) {
                        pet.damage += cycle.damage;
                        pet.pops += cycle.pops;
                    }
                }
            }
            if (cycle.companion.born != null and (slot.orbit != null or slot.air != none)) {
                cycle.companion.damage += cycle.damage;
                cycle.companion.pops += cycle.pops;
            }
            if (m.geraldo.ground(slot.slot)) |item| {
                item.damage += cycle.damage;
                item.pops += cycle.pops;
            }
            t.damage += cycle.damage;
            t.pops += cycle.pops;
            t.earned += cycle.earned;
            cycle.damage = 0;
            cycle.pops = 0;
            cycle.earned = 0;
            if (slot.ammo != 0 and cycle.spent_ammo != 0) if (t.magazine) |*mag| {
                mag.remaining = slot.ammo -| cycle.spent_ammo;
                if (mag.remaining == 0) {
                    t.magazine = null;
                    m.dirty = true;
                }
            };
            if (cycle.plane == null and slot.controller and slot.slot == 0 and slot.generation == t.generation) {
                t.ready = cycle.ready;
                if (slot.control != none) t.pointer = w.controls[slot.control];
            }
        }
        for (w.data.forests, w.forests) |spec, state| {
            const t = m.tower(w.data.weapons[spec.slot].owner) orelse continue;
            if (t.forest) |*plant| plant.state = state;
        }
        for (w.data.economy.accounts, w.economy.balances) |account, *balance| {
            const t = m.tower(account.owner) orelse continue;
            t.bank = balance.cash;
            t.interest = balance.interest_from;
            t.deposited = balance.deposited;
            t.earned += balance.earned;
            balance.earned = 0;
        }
        if (w.economy.loans.len > m.loans.len) {
            m.loans = try m.storage.allocator().dupe(@import("../economy/economy.zig").Loan, w.economy.loans);
        } else if (m.loans.len != 0) {
            @memcpy(m.loans[0..w.economy.loans.len], w.economy.loans);
            m.loans.len = w.economy.loans.len;
        }
        var changed = false;
        for (w.squadrons) |group| if (m.tower(group.owner)) |t| {
            t.defence = group.state;
        };
        for (w.heat.items) |*pulse| @import("../towers/abilities/heat.zig").deliver(pulse, m);
        w.heat.clearRetainingCapacity();
        if (w.recovery) |q| if (m.tower(q.owner)) |t| {
            t.recovery = q.state;
        };
        for (w.vigilantes) |v| {
            const t = m.tower(w.data.weapons[v.slot].owner) orelse continue;
            if (t.vigilante.last != v.state.last) {
                t.vigilante = v.state;
                changed = true;
            }
        }
        if (changed or wrath_changed) m.refresh();
        try m.abilities.harvest(m, w);
        if (w.boss.changed) @import("../boss/towers.zig").harvest(m, w);
        if (w.gunners.len != 0) @import("../towers/air/door_gunner.zig").harvest(m, w);
        if (w.rebind) redeploy.harvest(m, w);
    }

    fn finish(m: *Match, w: *World) !void {
        m.active = false;
        m.abilities.finish();
        // Simulation.Simulate (bf99d0) asks AutoStartNextRound (1289630)
        // after settling the cleared wave. The command clock keeps running.
        const auto = w.boss.event.current != none and m.lives > 0 and m.number < m.data().end;
        if (!auto) m.frame = 0;
        // Expiring Geraldo items release their final projectile before
        // the round clears non-persistent shots.
        if (m.lives > 0 and m.data().geraldo != null) try m.geraldo.finish(m, w);
        var kept: usize = 0;
        for (w.shots.items) |shot| {
            const owner = w.data.weapons[shot.weapon].owner;
            const attack = w.attack(shot.attack);
            // LightningRodEmit.Collide (fede90) creates a persistent
            // Age projectile. PCAT 117's synthetic rod has its lifespan
            // but omits roundsLeft (fabed0, fac060).
            const rod = w.data.weapons[shot.weapon].sky != null and std.mem.eql(u8, attack.projectile_name, "ProjectileModel_LightningRod");
            if (!shot.shred_hit and !rod and owner != -1 and shot.rounds >= attack.persist) continue;
            w.shots.items[kept] = shot;
            w.shots.items[kept].rounds += 1;
            kept += 1;
        }
        w.shots.items.len = kept;
        w.created.clearRetainingCapacity();
        for (w.sentries.items) |*s| s.fraction = 0;
        for (w.cycles[0..w.data.firing], w.data.weapons[0..w.data.firing]) |*cycle, slot| {
            // Weapon.RoundStart (f42b30) clears missedRate only. A shot
            // winding up when the wave ends still fires in the next wave.
            cycle.fraction = 0;
            cycle.clip = 0;
            cycle.signal = null;
            const a = w.attack(slot.attack);
            if (a.value(.shark_launcher)) {
                cycle.drag = null;
                cycle.latch = null;
                cycle.limited_until = 0;
            }
            if (a.burst > 1) {
                // BurstWeaponIncreasingArcBehavior.OnRoundEnd (f91360)
                // backdates lastEmission by the interval. Weapon.Process
                // (f41f80) still uses the current damage-adjusted rate.
                const period = if (slot.momentum != none and cycle.last_period != 0) cycle.last_period else a.period;
                cycle.last_emission = @as(i64, w.clock) - a.interval;
                cycle.ready = m.tick +| period -| a.interval;
                if (m.tower(slot.owner)) |t| t.first_bursts = &.{};
            }
            if (slot.controller and slot.slot == 0) if (m.tower(slot.owner)) |t| {
                t.ready = cycle.ready;
            };
        }
        try m.passRound(w);
        if (m.lives <= 0) m.phase = .defeat else if (w.boss.event.won or m.number >= m.data().end) m.phase = .victory else m.number += 1;
        m.dirty = true;
        if (auto) try m.beginWave();
    }

    fn passRound(m: *Match, w: *World) !void {
        for (w.data.graves) |*g| g.buckets = .{ g.buckets[1], g.buckets[2], g.buckets[3], 0 };
        // MonkeyCity.OnRoundPassed (106dd00) grants one free tower on
        // each completed round once the initial threshold is reached.
        if (m.lives > 0) for (m.towers.items) |*t| {
            if (t.paragon) |*p| p.rounds +|= 1;
            const city = m.profile(t).support.city orelse continue;
            t.city_rounds += 1;
            if (city.shop != none and t.city_rounds >= city.after) {
                // AddFreeTowerAfterRounds.OnRoundPassed (1009170) subtracts
                // the threshold. Monkey City keeps its accumulated count.
                if (city.periodic) {
                    if (t.lifted or @import("../maps/maps.zig").blocked(m, t)) continue;
                    t.city_rounds -= city.after;
                }
                m.stock[city.shop].free +|= 1;
            }
        };
        if (m.lives > 0) {
            if (m.data().powers.len != 0) @import("../powers/power_inventory.zig").finish(m);
            m.geraldo.from_xp = true;
            defer m.geraldo.from_xp = false;
            try hero.finish(m);
            @import("../maps/maps.zig").finish(m);
            // Spawner.CheckForRoundEnd (12b1a70) also flushes when
            // overlapping rounds clear, without resetting the 60-tick clock.
            try round.flushBloons(w, true);
            try w.shot_factory.shots(w.alloc, w.shots.items, w.tick, true);
        }
    }

    // Keep live projectiles and reloads across overlapping waves. The
    // next emission can start well before its predecessor awards XP.
    fn continueWaves(m: *Match) !void {
        const flow = &m.overlap;
        flow.changed = false;
        if (flow.next) {
            try flow.push(m.storage.allocator(), flow.spawned + 1);
            // RoundStart (bf83e0) records the current roundTime. Simulate
            // (bf99d0) keeps advancing it across the whole active interval.
            try m.beginWave();
        }
        while (flow.pop()) |finished| {
            m.number = finished;
            try m.ensureBound();
            const w = &m.world.?;
            const d = m.data();
            w.data.economy.reward = d.rounds[finished - d.start].reward;
            try @import("../towers/abilities/ability.zig").trigger(w, .end);
            @import("../economy/economy.zig").finish(&w.economy, w);
            try m.harvest(w);
            m.abilities.finish();
            if (m.lives > 0 and m.data().geraldo != null) try m.geraldo.finish(m, w);
            try m.passRound(w);
            m.dirty = true;
        }
        const completed = flow.completed();
        if (completed >= m.data().end or flow.current() == null) {
            m.active = false;
            m.world.?.active = false;
            m.frame = 0;
            m.number = completed;
            if (m.number >= m.data().end) m.phase = .victory else m.number += 1;
            flow.* = .{};
        } else m.number = completed + 1;
    }

    pub fn advance(m: *Match, ticks: u32, until_idle: bool) !void {
        if (ticks > model.max_frames or ticks > 0x7fffffff - m.tick) return error.ClockLimit;
        const end = m.tick + ticks;
        if (ticks > 0 and (m.active or (!until_idle and m.phase == .playing))) support.processZones(m);
        var rates_pending = false;
        if (ticks > 0) for (m.towers.items) |t| {
            if (t.pending_rates != 0 or t.pending_shinobi or t.pending_flagship) {
                rates_pending = true;
                break;
            }
        };
        while (m.active and m.tick < end) {
            var expired = false;
            for (m.towers.items) |*t| {
                // StartOfRoundRateBuff (10ca830) expires on the mutator
                // pass before Weapon.Process checks its next emission.
                if (t.opening_end == m.tick + 1) {
                    t.opening_end = 0;
                    m.dirty = true;
                }
                if (t.heat) |heat| if (heat.until <= m.clock + 1) {
                    t.heat = null;
                    m.dirty = true;
                };
                if (t.vigilante.expires == 0 or t.vigilante.expires > m.clock + 1) continue;
                t.vigilante.expires = 0;
                expired = true;
            }
            if (expired) m.refresh();
            if (m.maps.events.len != 0) @import("../maps/map_events.zig").before(m);
            if (m.maps.power.due <= m.tick + 1) try @import("../maps/map_towers.zig").dispatch(&m.maps.power, m);
            if (m.maps.gizmos.due <= m.clock + 1) m.maps.gizmos.before(m);
            try m.abilities.before(m, m.tick + 1, m.clock + 1);
            m.abilities.periodicTracks(m);
            const power_limit = if (m.data().powers.len != 0) try m.powers.tick(m, end) else end;
            try m.ensureBound();
            const w = &m.world.?;
            if (m.maps.fire.next <= m.tick + 1) try m.maps.fire.dispatch(m);
            var limit = @min(power_limit, m.abilities.limit(m, end), m.maps.power.due - 1, m.maps.fire.next - 1, m.maps.moab_due - 1, m.maps.boss_due - 1, m.tick +| (@min(m.maps.gizmos.due, m.maps.next_time) -| m.clock -| 1));
            if (m.maps.motion.moving or rates_pending or m.pending_sacrifices.items.len != 0) limit = @min(limit, m.tick + 1);
            for (m.towers.items) |*t| {
                if (t.heat) |heat| limit = @min(limit, m.tick +| (heat.until - m.clock - 1));
                if (t.temple.pending) limit = @min(limit, m.tick +| (t.temple.until - m.clock));
                if (t.opening_end > m.tick) limit = @min(limit, t.opening_end - 1);
                if (t.vigilante.expires != 0) limit = @min(limit, m.tick +| (t.vigilante.expires - m.clock - 1));
            }
            if (limit <= w.tick and !w.rebind) return error.StalledSimulation;
            while (w.active and !w.rebind and w.tick < limit) {
                if (m.events) |buf| w.events = buf.select(w.tick + 1);
                try round.advanceBound(w, m);
            }
            w.events = null;
            try m.harvest(w);
            // MonkeyTemple.Process (1071df0) follows the existing weapons.
            try @import("../towers/temple.zig").process(m);
            if (w.active and m.powers.links != 0) try @import("../powers/techbot.zig").trigger(m);
            // RotateAreaAction.PerformAction (12ccb90) appends Process
            // behind the weapons already registered at round end.
            if (m.maps.motion.moving) m.maps.motion.advance(m, .rotations);
            if (rates_pending) {
                m.activateRateZones();
                rates_pending = false;
            }
            if (m.maps.power.pending) @import("../maps/map_towers.zig").deliver(&m.maps.power, m);
            if (w.map_counters.len != 0 and w.rebind) @import("../maps/map_fire.zig").deliver(m);
            if (m.pending_sacrifices.items.len != 0) {
                for (w.weapon_order.slots) |i| {
                    const slot = w.data.weapons[i];
                    if (slot.not_before > w.tick and w.attack(slot.attack).has(.supply)) w.cycles[i].dispenser.order = null;
                }
                m.pending_sacrifices.clearRetainingCapacity();
                m.dirty = true;
            }
            if (!w.active) try m.finish(w) else {
                if (w.rebind) m.dirty = true;
                try m.abilities.periodic(m);
                if (m.overlap.changed) try m.continueWaves();
            }
        }
        if (!until_idle and m.phase == .playing) {
            if (rates_pending) m.activateRateZones();
            try m.idle(end);
        }
    }

    fn activateRateZones(m: *Match) void {
        for (m.towers.items) |*t| {
            t.pending_rates = 0;
            t.pending_shinobi = false;
            t.pending_flagship = false;
        }
        m.refresh();
    }

    fn hasIdleWork(m: *const Match) bool {
        for (m.towers.items) |*t| if (t.trip) |trip| {
            if (trip.stage != .carried) return true;
        };
        for (m.abilities.slots.items) |*s| if (s.blade != null) return true;
        return m.world != null and round.hasIdleWork(&m.world.?);
    }

    // Skip empty spans without ticking the wave, stock income or cooldowns.
    // A pending delivery, pickup, shift or absolute-time effect can split a span.
    fn idle(m: *Match, end: u32) !void {
        while (m.tick < end) {
            const start_tick = m.tick;
            if (m.maps.motion.moving) m.maps.motion.advance(m, .idle);
            try m.abilities.before(m, m.tick + 1, m.clock);
            if (m.maps.power.due <= m.tick + 1) try @import("../maps/map_towers.zig").dispatch(&m.maps.power, m);
            if (m.maps.fire.next <= m.tick + 1) {
                try m.ensureBound();
                try m.maps.fire.dispatch(m);
            }
            const motion_limit = if (m.maps.motion.moving) m.tick + 1 else end;
            const limit = @min(m.abilities.absoluteLimit(m, motion_limit), m.maps.power.due - 1, m.maps.fire.next - 1);
            if (m.hasIdleWork()) {
                try m.ensureBound();
                const w = &m.world.?;
                try round.idle(w, limit);
                try m.harvest(w);
                if (w.rebind) m.dirty = true;
            } else m.tick = limit;
            const elapsed = m.tick - start_tick;
            for (m.towers.items) |*t| {
                t.ready +|= elapsed;
                t.changed +|= elapsed;
            }
            if (m.world) |*w| {
                w.tick = m.tick;
                for (w.cycles) |*c| {
                    c.ready +|= elapsed;
                    if (c.pending != null) c.due +|= elapsed;
                    if (c.checked) |*checked| checked.* +|= elapsed;
                }
                for (w.sentries.items) |*s| {
                    s.ready +|= elapsed;
                    s.expires +|= elapsed;
                }
            }
        }
    }
};

test "disabled resale also disables Favored Trades" {
    var t = Tower{ .id = 1, .shop = 0, .profile = 0, .pos = .{}, .terrain = .{}, .worth = 1000 };
    t.trade.resale = 0.125;
    try std.testing.expectEqual(@as(f32, 0), t.sale(0));
    try std.testing.expectEqual(@as(f32, 625), t.sale(0.5));
}

fn paragonTestWorld(a: std.mem.Allocator) !World {
    return World.initPrepared(a, .{
        .tick = 0,
        .lives = 1,
        .shield = 0,
        .cash = 0,
        .next_bloon = 3,
        .next_shot = 2,
        .paths = &.{.{ .length = 100, .spawn = 0, .leak = 100, .segments = &.{.{ 0, 0, 1, 0, 100 }} }},
        .layers = &.{.{ .hp = 1, .step = 1, .speed = 1, .radius = 1, .danger = 1, .cash = 1, .leak = 1, .properties = 0, .camo = false, .moab = false, .distribute = true, .grow_frames = 180 }},
        .attacks = &.{.{ .step = 1, .lifetime = 30, .damage = 1, .pierce = 1, .radius = 1, .period = 30, .reach = 100, .camo = false, .sees_camo = false }},
        .weapons = &.{.{ .owner = 1, .attack = 0, .pos = .{}, .mode = .Strong, .income = 1, .ready = 0 }},
        .firing = 1,
        .schedule = &.{},
        .shots = &.{},
        .bloons = &.{
            .{ .id = 1, .path = 0, .layer = 0, .hp = 1, .pos = .{ .x = 40 }, .distance = 40 },
            .{ .id = 2, .path = 0, .layer = 0, .hp = 1, .pos = .{ .x = 20 }, .distance = 20 },
        },
    }, &.{.{ .count = 0, .height_count = 0, .heights = null, .points = &.{} }});
}

test "live sentry credits both pop counters and a detached shot credits neither" {
    var arena = Arena.init(std.testing.allocator);
    defer arena.deinit();
    var w = try paragonTestWorld(arena.allocator());
    try w.sentries.append(w.alloc, .{ .id = 7, .slot = 0, .spawner = 0, .choice = 0, .pos = .{}, .height = 0, .mode = .First, .expires = 10 });
    var shot = @import("../combat/projectile.zig").Shot{ .id = 1, .sentry = 7, .weapon = 0, .attack = 0, .pos = .{}, .dir = .{}, .ttl = 1, .pierce = 2, .height = 0, .step = 0, .radius = 1, .origin = .{} };
    const damage = @import("../combat/damage.zig");
    try damage.degrade(&w, &shot, 0, 0, 0, 1, &.{});
    try std.testing.expectEqual(1, w.sentries.items[0].pops);
    try std.testing.expectEqual(1, w.cycles[0].pops);
    w.sentries.clearRetainingCapacity();
    try damage.degrade(&w, &shot, 1, 0, 0, 1, &.{});
    try std.testing.expectEqual(1, w.cycles[0].pops);
    try std.testing.expectEqual(1, w.cycles[0].damage);
}

test "airborne Strong fallback uses path order inside its firing sector" {
    var arena = Arena.init(std.testing.allocator);
    defer arena.deinit();
    var w = try paragonTestWorld(arena.allocator());
    const air = @import("../catalog/types/air.zig");
    const config = air.Config{ .circle = 20, .speed = 60, .turn = 1 };
    const wing = try config.setup(.First, .{}, 0, &.{}, 0);
    var live = [_]air.State{wing.initial};
    live[0].angle = (Vec{ .x = 1 }).rotation();
    w.aircraft = &live;
    w.data.aircraft = &.{wing};
    var weapon = w.data.weapons[0];
    weapon.air = 0;
    var attack = w.data.attacks[0];
    attack.airborne = true;
    attack.filter.relative = true;
    attack.filter.sector = .{ 0, 60 };
    const select = @import("../bloons/bloon.zig").select;
    try std.testing.expectEqual(2, select(&w, weapon, &attack, null, null).?.id);
    weapon.air = none;
    attack.airborne = false;
    attack.filter = .{};
    try std.testing.expectEqual(1, select(&w, weapon, &attack, null, null).?.id);
}

test "scatter sites use the unpadded radius and retain their launch permutation" {
    var arena = Arena.init(std.testing.allocator);
    defer arena.deinit();
    var w = try paragonTestWorld(arena.allocator());
    const supply = @import("../towers/supply.zig");
    const launch = try supply.scatterTargets(&w, 16);
    try std.testing.expectEqual(2, launch.len);
    try std.testing.expectEqual(2, w.rng.draws);
    const first = launch[0];
    try supply.segments(&w, &w.scatter, .{}, 16, null);
    try std.testing.expectEqual(3, w.scatter.items.len);
    w.scatter.items[0].center = 0;
    try std.testing.expectEqualDeep(first, launch[0]);
}

test "an inherited spike zone timer survives outside until a real exit" {
    var arena = Arena.init(std.testing.allocator);
    defer arena.deinit();
    var w = try paragonTestWorld(arena.allocator());
    const forest = @import("../towers/forest.zig");
    var spec = @import("../catalog/types/status.zig").grow_block;
    spec.name = "spikes";
    spec.frames = 120;
    spec.dot = 0;
    spec.interval = 30;
    spec.immediate = true;
    w.data.effects = &.{spec};
    const zone = forest.Setup{
        .slot = 0,
        .limit = 30,
        .growth = 0,
        .step = 5,
        .rings = &.{},
        .areas = &.{.{ .radius = 30, .on_screen = false, .effect = 0 }},
        .initial = .{ .radius = 30, .generated = 30, .ring = 0 },
    };
    var state = zone.initial;
    var members = std.AutoHashMap(u32, void).init(w.alloc);
    const child = &w.bloons.items[0];
    try @import("../bloons/status.zig").attach(&w, child, 0, 0, 0);
    try forest.process(&state, &w, &zone, true, &members);
    try std.testing.expectEqual(1, child.effects.len);
    child.pos.x = 25;
    try forest.process(&state, &w, &zone, true, &members);
    try std.testing.expectEqual(1, child.effects.len);
    child.pos.x = 40;
    try forest.process(&state, &w, &zone, true, &members);
    try std.testing.expectEqual(0, child.effects.len);
}
