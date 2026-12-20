//! State and storage for one round. Stable array order is part of the simulation contract.
//! The round driver in round.zig coordinates the runtime systems.
const std = @import("std");
const ability_state = @import("state/abilities.zig");
const tower_state = @import("state/towers.zig");
const boss_state = @import("state/boss.zig");
const map_state = @import("state/maps.zig");
const hero_state = @import("state/heroes.zig");
const model = @import("../catalog/model.zig");
const track = @import("../core/track.zig");
const projectile = @import("state/projectile.zig");
const Shot = projectile.Shot;
const Bloon = @import("../catalog/types/bloon.zig").Bloon;
const ProcessList = @import("process.zig").ProcessList;
const factory_order = @import("factory.zig");
const Cycle = @import("state/weapon.zig").Cycle;
const emission = @import("../combat/emission.zig");
const Economy = @import("state/economy.zig").Economy;
const supply = @import("../catalog/types/supply.zig");
const Air = @import("../catalog/types/air.zig").State;
const scrap = tower_state.Scrapper;
const ability = @import("../catalog/types/ability.zig");

const diagnostics = @import("events.zig");
const status = @import("../catalog/types/status.zig");

// Runtime mutator metadata absent from the serialized effect table.
const Mutators = struct {
    grow_block: u32 = model.none,
    last_unique: []const bool = &.{},
};

// PCAT 96 stores masks without the tag dictionary. Recover Moabs only
// when exactly one bit distinguishes all MOAB classes from other layers.
fn moabTag(layers: []const model.Layer) u64 {
    var common: u64 = std.math.maxInt(u64);
    var other: u64 = 0;
    var found = false;
    for (layers) |layer| {
        if (layer.moab) {
            found = true;
            common &= layer.tags;
        } else other |= layer.tags;
    }
    const unique = common & ~other;
    return if (found and @popCount(unique) == 1) unique else 0;
}

pub const World = struct {
    events: ?*diagnostics.Buffer = null,
    brackets: std.ArrayList(@import("../catalog/types/projectiles.zig").Seeking.Bracket) = .empty,

    boss: boss_state.Session = .{},
    gunners: []const tower_state.DoorGunner.Binding = &.{},
    map_power: ?*map_state.Towers.State = null,
    map_actor: ?*map_state.Actor.State = null,
    map_speed: f32 = 1,
    map_counters: []map_state.Fire.Counter = &.{},
    benjamin: []const hero_state.Benjamin.Entry = &.{},
    candidates: std.ArrayList(@import("../catalog/types/bloon.zig").Aim) = .empty,
    targets: @import("../combat/targeting.zig").Frame,
    collisions: @import("../combat/grid.zig").Grid = .{},
    moab_tag: u64,
    blockers: @import("../combat/grid.zig").Grid = .{},
    heat: std.ArrayList(ability_state.Heat.Pulse) = .empty,
    holds: usize = 0,
    cursor_active: bool = true,
    check_psi: bool = false,
    blast: ?ability_state.Mines.Blast = null,
    wards: std.ArrayList(ability_state.Ward) = .empty,
    hexes: std.ArrayList(hero_state.Hex.Jump) = .empty,
    rods: std.ArrayList(tower_state.Sky.Rod) = .empty,
    gust_until: u32 = 0,
    charged_until: u32 = 0,
    alloc: std.mem.Allocator,
    data: model.Inputs,
    variants: []const model.Attack = &.{},
    caches: []const track.Cache,
    junctions: []track.Cursor = &.{},
    cached: bool,
    // AdditionalCollisions (12eef40) returns the model's circle array.
    // SetRotation (12f4e20) rewrites it. Keep the last writer per shared group
    // inside this match so independent worlds never share mutable geometry.
    collision_axes: []track.Vec,
    rng: @import("../core/random.zig").Stream,
    tick: u32,
    frame: u32 = 0,
    active: bool = true,
    overlap: ?*@import("overlap.zig").State = null,
    dragging: bool = false,
    preemptive: bool = false,
    spikes: ?ability_state.Spikeageddon.Volley = null,
    carpet: ?ability_state.Carpet.Run = null,
    primordial: ?@import("../towers/primordial.zig").State = null,
    strike: ?ability_state.FinalStrike.Countdown = null,
    rebind: bool = false,
    resistance: ?@import("../catalog/types/support.zig").Resistance = null,
    blades: []ability_state.Blades.Entry = &.{},
    squadrons: []@import("../towers/air/comanche.zig").Group = &.{},
    supplies: std.ArrayList(tower_state.Resupply.Pending) = .empty,
    streak: ?tower_state.Timing.Streak = null,
    single_out: ?tower_state.Sniper.Charge = null,
    magus: ?@import("state/magus.zig").State = null,
    hooks: ?tower_state.Grapple.Manager = null,
    rabbit: ?@import("state/rabbit.zig").State = null,
    idols: []ability_state.Idol.Zone = &.{},
    blowback: f32 = 1,
    recovery: ?@import("state/bloons.zig").Leak.Recovery = null,
    corvus: ?@import("state/corvus.zig").Manager = null,
    vigilantes: []hero_state.Vigilante.Entry = &.{},
    leaked: bool = false,
    rbe_tick: u32 = model.none,
    rbe: f32 = 0,
    cash: f64,
    economy: Economy,
    momentum: []@import("../catalog/types/timing.zig").Momentum,
    spots: []supply.Spots,
    controls: []supply.Pointer,
    forests: []@import("../catalog/types/forest.zig").State,
    aircraft: []Air,
    scrappers: []scrap.State,
    timers: []ability.Timer,
    sequences: []ability.Sequence,
    clock: u32,
    scatter: supply.Spots = .empty,
    // Total shown by the bridge, with extra shield tracked separately
    // so that only the standard pool receives a round-start recharge.
    shield: f64,
    extra_shield: f64,
    lives: f64,
    next_bloon: u32,
    process_list: ProcessList,
    mutators: Mutators,
    next_shot: u32,
    cursor: usize = 0,
    bloons: std.ArrayList(Bloon) = .empty,
    factory: factory_order.Factory = .{},
    shot_factory: factory_order.Factory = .{},
    shots: std.ArrayList(Shot) = .empty,
    sentries: std.ArrayList(@import("../catalog/types/deployments.zig").Sentry.Unit) = .empty,
    created: std.ArrayList(Shot) = .empty,
    fires: std.ArrayList(@import("state/weapon.zig").Fire) = .empty,
    fire_count: u64 = 0,
    branches: @import("../combat/branches.zig").Work = .{},
    after: std.ArrayList(u32) = .empty,
    contacts: std.ArrayList(projectile.Contact) = .empty,
    spread: std.ArrayList(emission.Roll) = .empty,
    cycles: []Cycle,
    weapon_order: @import("process.zig").Order,

    pub fn record(self: *const World, kind: diagnostics.Kind, shot: ?*const Shot, process: ?usize, actor: ?usize, bucket: ?usize, rejected: ?diagnostics.Rejection) void {
        const buf = self.events orelse return;
        var row = diagnostics.Event{ .kind = kind, .draws = self.rng.draws, .process = process, .bucket = bucket, .rejected = rejected };
        if (shot) |p| {
            row.shot = p.id;
            row.age = p.elapsed;
            row.search_at = p.motion.search_at;
            row.owner = self.data.weapons[p.weapon].owner;
            row.target = p.target;
            row.factory = if (p.factory_slot == model.none) null else p.factory_slot;
            row.history = p.hits.items.len;
            row.pierce = p.pierce;
            row.x = p.pos.x;
            row.y = p.pos.y;
        }
        if (actor) |i| {
            const b = &self.bloons.items[i];
            row.bloon = b.id;
            row.layer = b.layer;
            row.hp = b.hp;
            row.x = b.pos.x;
            row.y = b.pos.y;
        }
        buf.record(row);
    }

    pub fn queueShot(self: *World, shot: Shot) !void {
        if (self.created.items.len >= model.max_entities) return error.TooManyProjectiles;
        try self.process_list.register(.{ .shot = shot.id });
        try self.created.append(self.alloc, shot);
        self.record(.queued, &shot, null, null, null, null);
    }

    pub fn init(alloc: std.mem.Allocator, data: model.Inputs, caches: []const track.Cache) !World {
        try data.validate(caches);
        return initPrepared(alloc, data, caches);
    }

    // A catalog has already checked the immutable graph. Match bindings
    // contain only indices constructed in this library.
    pub fn initPrepared(alloc: std.mem.Allocator, data: model.Inputs, caches: []const track.Cache) !World {
        return initBound(alloc, data, caches, try data.lastUniqueMutators(alloc), null);
    }

    pub fn initBound(alloc: std.mem.Allocator, data: model.Inputs, caches: []const track.Cache, last_unique: []const bool, prior: ?*const ProcessList) !World {
        var world = World{
            .process_list = if (prior) |list| try list.clone(alloc) else .{ .alloc = alloc },
            .alloc = alloc,
            .data = data,
            .mutators = .{ .last_unique = last_unique },
            .caches = caches,
            .cached = caches[0].count != 0,
            .collision_axes = try alloc.alloc(track.Vec, data.layers.len),
            .moab_tag = data.moab_tag orelse moabTag(data.layers),
            .blockers = try .blockers(alloc, data.terrain.circles),
            .targets = try .init(alloc, data.paths.len),
            .rng = data.rng orelse @import("../core/random.zig").Stream.init(data.seed),
            .tick = data.tick,
            .frame = data.frame,
            .leaked = data.leaked,
            .cash = data.cash,
            .economy = try Economy.init(alloc, &data.economy),
            .momentum = try alloc.dupe(@import("../catalog/types/timing.zig").Momentum, data.momentum),
            .weapon_order = try .init(alloc, data.early, data.firing),
            .spots = try alloc.alloc(supply.Spots, data.firing),
            .controls = try alloc.dupe(supply.Pointer, data.controls),
            .forests = try alloc.alloc(@import("../catalog/types/forest.zig").State, data.forests.len),
            .aircraft = try alloc.alloc(Air, data.aircraft.len),
            .scrappers = try alloc.alloc(scrap.State, data.scrappers.len),
            .timers = try alloc.dupe(ability.Timer, data.timers),
            .sequences = try alloc.dupe(ability.Sequence, data.sequences),
            .clock = data.clock,
            .shield = data.shield,
            .extra_shield = data.extra_shield,
            .lives = data.lives,
            .next_bloon = data.next_bloon,
            .next_shot = data.next_shot,
            .cycles = try alloc.alloc(Cycle, data.weapons.len),
        };
        for (data.zones) |zone| {
            if (!zone.grow) continue;
            const specs = try alloc.alloc(status.Spec, data.effects.len + 1);
            @memcpy(specs[0..data.effects.len], data.effects);
            world.mutators.grow_block = @intCast(data.effects.len);
            specs[world.mutators.grow_block] = status.grow_block;
            world.data.effects = specs;
            break;
        }
        @memset(world.spots, .empty);
        @memset(world.collision_axes, .{ .y = 1 });
        for (data.bloons) |b| world.collisionAxis(b.layer).* = b.axis;
        try world.sentries.appendSlice(alloc, data.sentries);
        for (data.forests, world.forests) |s, *forest| forest.* = s.initial;
        for (data.aircraft, world.aircraft) |s, *a| a.* = s.initial;
        for (data.scrappers, world.scrappers) |s, *state| state.* = try .init(alloc, s.initial);
        for (data.weapons, world.cycles) |w, *c| c.* = .{
            .drag = w.drag,
            .bird = if (w.nest) |n| n.initial else null,
            .ready = w.ready,
            .next_site = w.next_site,
            .limited_until = w.limited_until,
            .volley = w.volley,
            .clip = w.clip,
            .fraction = w.fraction,
            .pending = w.pending,
            .due = w.due,
            .timing = w.timing,
            .dispenser = w.dispenser,
            .beam = w.beam,
            .delayed = w.delayed,
            .signal = w.signal,
            .last_point = w.last_point,
            .checked = w.checked,
            .visible = w.visible,
        };
        for (data.weapons[0..data.firing]) |w| {
            if (w.drag != null) world.dragging = true;
            if (w.preemptive != model.none) world.preemptive = true;
        }
        try world.bloons.appendSlice(alloc, data.bloons);
        try world.process_list.indexBloons(world.bloons.items);
        for (data.bloons) |b| if (b.psi != null) {
            world.holds += 1;
        };
        var chains: std.ArrayList(*@import("state/lightning.zig").Chain) = .empty;
        for (data.shots) |shot| {
            const p = try Shot.load(alloc, shot, &chains);
            const entries = if (shot.queued) &world.created else &world.shots;
            if (entries.items.len >= model.max_entities) return error.TooManyProjectiles;
            try entries.append(alloc, p);
        }
        if (prior == null) try world.process_list.load(&world);
        return world;
    }

    // DistributeCash.PostDegrade (1328e30) queries the bloon's spawnRound,
    // inherited by its children (1362320), even after the next wave starts.
    pub fn waveIncome(self: *const World, wave: u32) ?f32 {
        const flow = self.overlap orelse return null;
        for (flow.pending.items) |r| if (r.n == wave) return r.income;
        return null;
    }

    pub fn attack(self: *const World, id: u32) *const model.Attack {
        const base = self.data.attacks;
        return if (id < base.len) &base[id] else &self.variants[id - base.len];
    }

    pub fn indexOf(self: *const World, id: u32) ?usize {
        const index = &self.process_list.bloons;
        if (index.get(id)) |i| return if (self.bloons.items[i].hp != 0) i else null;
        // Damage may still be resolving unpublished siblings at the tail.
        const first = index.count;
        for (self.bloons.items[first..], first..) |b, i| if (b.id == id and b.hp != 0) return i;
        return null;
    }

    pub fn collisionAxis(self: *const World, layer: u32) *track.Vec {
        const group = self.data.layers[layer].collision_axis;
        return &self.collision_axes[if (group == model.none) layer else group];
    }

    pub fn factoryOrder(self: *const World) factory_order.Iterator {
        return self.factory.order(self.bloons.items.len);
    }

    pub fn addBloon(self: *World, b: Bloon) !void {
        try self.process_list.registerBloon(b.id, self.bloons.items.len);
        try self.bloons.append(self.alloc, b);
    }

    pub fn addShot(self: *World, shot: Shot) !void {
        if (self.shots.items.len >= model.max_entities) return error.TooManyProjectiles;
        if (self.corvus) |*manager| if (self.attack(shot.attack).get(.mana)) |amount| manager.add(amount);
        try self.process_list.register(.{ .shot = shot.id });
        try self.process_list.syncShots(self.shots.items);
        try self.process_list.shots.put(self.alloc, shot.id, self.shots.items.len);
        try self.shots.append(self.alloc, shot);
        self.record(.emitted, &shot, self.shots.items.len - 1, null, null, null);
        if (self.boss.actors.items.len != 0) boss_state.burn(self, &self.shots.items[self.shots.items.len - 1]);
    }

    pub fn rolls(self: *World, a: *const model.Attack, burst_angle: ?f32) ![]const emission.Roll {
        if (!a.has(.spread)) return &.{};
        try self.spread.resize(self.alloc, a.count);
        emission.variations(&self.rng, a, burst_angle, self.spread.items);
        return self.spread.items;
    }

    pub fn flush(self: *World) !void {
        if (self.created.items.len == 0) return;
        if (self.shots.items.len + self.created.items.len > model.max_entities) return error.TooManyProjectiles;
        if (self.boss.actors.items.len != 0) for (self.created.items) |*shot| boss_state.burn(self, shot);
        try self.process_list.syncShots(self.shots.items);
        for (self.created.items, self.shots.items.len..) |*shot, i|
            try self.process_list.shots.put(self.alloc, shot.id, i);
        try self.shots.appendSlice(self.alloc, self.created.items);
        if (self.events != null) for (self.created.items, self.shots.items.len - self.created.items.len..) |*shot, i| {
            self.record(.published, shot, i, null, null, null);
        };
        self.created.clearRetainingCapacity();
    }

    // BloonManager.UpdateBloonCounts counts the active layer's full leak
    // damage, including partially damaged blimps. Cache at first use.
    pub fn totalRbe(self: *World) f32 {
        if (self.rbe_tick != self.tick) {
            self.rbe_tick = self.tick;
            self.rbe = 0;
            for (self.bloons.items) |b| {
                if (b.hp > 0) self.rbe += self.data.layers[b.layer].leak;
            }
        }
        return self.rbe;
    }
};
