//! One round of a match. Stable array order is part of the simulation contract.
const std = @import("std");
const model = @import("../catalog/model.zig");
const track = @import("../core/track.zig");
const projectile = @import("../combat/projectile.zig");
const Shot = projectile.Shot;
const Bloon = @import("../bloons/bloon.zig").Bloon;
const factory_order = @import("factory.zig");
const Cycle = @import("../towers/weapon.zig").Cycle;
const emission = @import("../combat/emission.zig");
const Economy = @import("../economy/economy.zig").Economy;
const supply = @import("../towers/supply.zig");
const Air = @import("../towers/air/air.zig").State;
const scrap = @import("../towers/scrapper.zig");
const ability = @import("../towers/abilities/ability.zig");

const diagnostics = @import("events.zig");
const status = @import("../bloons/status.zig");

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
    brackets: std.ArrayList(@import("../combat/flight.zig").Bracket) = .empty,

    boss: @import("../boss/state.zig").Session = .{},
    gunners: []const @import("../towers/air/door_gunner.zig").Binding = &.{},
    map_power: ?*@import("../maps/map_towers.zig").State = null,
    map_actor: ?*@import("../maps/map_actor.zig").State = null,
    map_speed: f32 = 1,
    map_counters: []@import("../maps/map_fire.zig").Counter = &.{},
    benjamin: []const @import("../towers/heroes/benjamin.zig").Entry = &.{},
    candidates: std.ArrayList(@import("../bloons/bloon.zig").Aim) = .empty,
    targets: @import("../combat/targeting.zig").Frame,
    collisions: @import("../combat/grid.zig").Grid = .{},
    moab_tag: u64,
    blockers: @import("../combat/grid.zig").Grid = .{},
    heat: std.ArrayList(@import("../towers/abilities/heat.zig").Pulse) = .empty,
    holds: usize = 0,
    cursor_active: bool = true,
    check_psi: bool = false,
    blast: ?@import("../towers/mines.zig").Blast = null,
    wards: std.ArrayList(@import("../towers/abilities/ward.zig").Ward) = .empty,
    hexes: std.ArrayList(@import("../towers/heroes/hex.zig").Jump) = .empty,
    rods: std.ArrayList(@import("../towers/sky.zig").Rod) = .empty,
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
    spikes: ?@import("../towers/abilities/spikeageddon.zig").Volley = null,
    carpet: ?@import("../towers/air/carpet.zig").Run = null,
    primordial: ?@import("../towers/primordial.zig").State = null,
    strike: ?@import("../towers/abilities/final_strike.zig").Countdown = null,
    rebind: bool = false,
    resistance: ?@import("../towers/support.zig").Resistance = null,
    blades: []@import("../towers/abilities/blades.zig").Entry = &.{},
    squadrons: []@import("../towers/air/comanche.zig").Group = &.{},
    supplies: std.ArrayList(@import("../economy/resupply.zig").Pending) = .empty,
    streak: ?@import("../towers/timing.zig").Streak = null,
    single_out: ?@import("../towers/sniper.zig").Charge = null,
    magus: ?@import("../towers/magus.zig").State = null,
    hooks: ?@import("../towers/grapple.zig").Manager = null,
    rabbit: ?@import("../towers/rabbit.zig").State = null,
    idols: []@import("../towers/abilities/idol.zig").Zone = &.{},
    blowback: f32 = 1,
    recovery: ?@import("../bloons/leak.zig").Recovery = null,
    corvus: ?@import("../towers/heroes/corvus.zig").Manager = null,
    vigilantes: []@import("../towers/heroes/vigilante.zig").Entry = &.{},
    leaked: bool = false,
    rbe_tick: u32 = model.none,
    rbe: f32 = 0,
    cash: f64,
    economy: Economy,
    momentum: []@import("../towers/timing.zig").Momentum,
    spots: []supply.Spots,
    controls: []supply.Pointer,
    forests: []@import("../towers/forest.zig").State,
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
    effect_order: u64 = 0,
    grow_block: u32 = model.none,
    due_effects: status.Due = .empty,
    next_shot: u32,
    cursor: usize = 0,
    bloons: std.ArrayList(Bloon) = .empty,
    factory: factory_order.Factory = .{},
    shot_factory: factory_order.Factory = .{},
    shots: std.ArrayList(Shot) = .empty,
    sentries: std.ArrayList(@import("../towers/sentry.zig").Unit) = .empty,
    created: std.ArrayList(Shot) = .empty,
    fires: std.ArrayList(@import("../towers/weapon.zig").Fire) = .empty,
    fire_count: u64 = 0,
    branches: @import("../combat/branches.zig").Work = .{},
    after: std.ArrayList(u32) = .empty,
    contacts: std.ArrayList(projectile.Contact) = .empty,
    spread: std.ArrayList(emission.Roll) = .empty,
    cycles: []Cycle,
    child_turns: std.ArrayList(u32) = .empty,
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
        try self.created.append(self.alloc, self.registerShot(shot));
        self.record(.queued, &shot, null, null, null, null);
    }

    pub fn init(alloc: std.mem.Allocator, data: model.Inputs, caches: []const track.Cache) !World {
        try data.validate(caches);
        return initPrepared(alloc, data, caches);
    }

    // A catalog has already checked the immutable graph. Match bindings
    // contain only indices constructed in this library.
    pub fn initPrepared(alloc: std.mem.Allocator, data: model.Inputs, caches: []const track.Cache) !World {
        var world = World{
            .alloc = alloc,
            .data = data,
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
            .momentum = try alloc.dupe(@import("../towers/timing.zig").Momentum, data.momentum),
            .weapon_order = try .init(alloc, data.early, data.firing),
            .spots = try alloc.alloc(supply.Spots, data.firing),
            .controls = try alloc.dupe(supply.Pointer, data.controls),
            .forests = try alloc.alloc(@import("../towers/forest.zig").State, data.forests.len),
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
            world.grow_block = @intCast(data.effects.len);
            specs[world.grow_block] = status.grow_block;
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
        for (data.bloons) |b| if (b.psi != null) {
            world.holds += 1;
        };
        var chains: std.ArrayList(*@import("../combat/lightning.zig").Chain) = .empty;
        for (data.shots) |shot| {
            const p = try Shot.load(alloc, shot, &chains);
            if (shot.queued) try world.created.append(alloc, p) else try world.addShot(p);
        }
        return world;
    }

    pub fn attack(self: *const World, id: u32) *const model.Attack {
        const base = self.data.attacks;
        return if (id < base.len) &base[id] else &self.variants[id - base.len];
    }

    pub fn indexOf(self: *const World, id: u32) ?usize {
        for (self.bloons.items, 0..) |b, i| if (b.id == id and b.hp != 0) return i;
        return null;
    }

    pub fn collisionAxis(self: *const World, layer: u32) *track.Vec {
        const group = self.data.layers[layer].collision_axis;
        return &self.collision_axes[if (group == model.none) layer else group];
    }

    pub fn factoryOrder(self: *const World) factory_order.Iterator {
        return self.factory.order(self.bloons.items.len);
    }

    // Simulate visits registered processes in creation order. In particular,
    // a later split in the same tick must move after this shot steers.
    fn registerShot(self: *const World, shot: Shot) Shot {
        var registered = shot;
        if (shot.elapsed == 0) registered.next_bloon_at_emit = self.next_bloon;
        return registered;
    }

    pub fn addShot(self: *World, shot: Shot) !void {
        if (self.shots.items.len >= model.max_entities) return error.TooManyProjectiles;
        if (self.corvus) |*manager| if (self.attack(shot.attack).mana) |amount| manager.add(amount);
        try self.shots.append(self.alloc, self.registerShot(shot));
        self.record(.emitted, &shot, self.shots.items.len - 1, null, null, null);
        if (self.boss.actors.items.len != 0) @import("../boss/heat.zig").burn(self, &self.shots.items[self.shots.items.len - 1]);
    }

    pub fn rolls(self: *World, a: *const model.Attack) ![]const emission.Roll {
        if (a.spread == null) return &.{};
        try self.spread.resize(self.alloc, a.count);
        emission.variations(&self.rng, a, self.spread.items);
        return self.spread.items;
    }

    pub fn flush(self: *World) !void {
        if (self.shots.items.len + self.created.items.len > model.max_entities) return error.TooManyProjectiles;
        if (self.boss.actors.items.len != 0) for (self.created.items) |*shot| @import("../boss/heat.zig").burn(self, shot);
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

    // Age.OnRoundPassed (fac060) and Age.Process (fac3f0) separately
    // govern survival across a boundary and which clock consumes lifetime.
    fn collisionsPass(self: *World, comptime between_rounds: bool) !void {
        if (self.boss.actors.items.len != 0) @import("../boss/storm.zig").projectiles(self, true);
        // CollisionChecker.Process (1271b20) enumerates the projectile
        // factory. Travel delegates still run in creation order.
        try self.shot_factory.shots(self.alloc, self.shots.items, self.tick, false);
        // Imported shots can lack a process boundary. Freeze their upper
        // bound before a collision can create a younger sibling.
        const bloon_limit = self.next_bloon;
        var order = self.shot_factory.order(self.shots.items.len);
        while (order.next()) |index| {
            const shot = &self.shots.items[index];
            if (shot.shred_hit) {
                const owner = self.data.weapons[shot.weapon];
                if (owner.sold or owner.scrapper == model.none or
                    self.data.scrappers[owner.scrapper].hit != shot.attack) shot.ttl = 0;
                continue;
            }
            if (shot.orbit_index != model.none) {
                // Orbit.Process owns these transforms. A stunned owner
                // skips its turn and the display is removed at compaction.
                if (!between_rounds) shot.ttl = 0;
                continue;
            }
            if (between_rounds and !self.attack(shot.attack).absolute_age) continue;
            if (shot.elapsed == 0 and shot.next_bloon_at_emit == model.none) shot.next_bloon_at_emit = bloon_limit;
            self.record(.collision, shot, index, null, null, null);
            try shot.checkCollisions(self);
        }
        try self.collisions.beginFill(self.alloc, self.bloons.items.len);
        var actors = self.factoryOrder();
        while (actors.next()) |i| {
            const b = &self.bloons.items[i];
            if (b.hp != 0) self.collisions.addSlot(i, actors.slot, b.pos, self.data.layers[b.layer].radius);
        }
        // Contact callbacks have already emitted their children. Publish
        // them after the factory iterator closes, before weapon emissions.
        try self.flush();
    }

    // Only entries visited by the collision pass have travel_due set.
    // ArriveAtTarget.Process (face00) expires the parent on its own turn,
    // after the pre-existing weapons. Its children join the next pass.
    fn finishTravel(self: *World) !void {
        var count: usize = 0;
        for (self.shots.items, 0..) |*shot, i| {
            // CarryProjectile.OnDestroy (1320a10) also cancels an icicle
            // attached and stripped by the very same damage event. A new
            // projectile has no travel turn on which to notice this.
            if (shot.carrier) |host| if (Shot.carrierBloon(self, host) == null) continue;
            if (shot.ttl > 0 and (shot.shred_hit or shot.pierce > 0 or self.attack(shot.attack).keep_empty)) {
                if (i != count) self.shots.items[count] = shot.*;
                count += 1;
            }
        }
        self.shots.items.len = count;
        try self.flush();
        if (self.boss.actors.items.len != 0) @import("../boss/storm.zig").projectiles(self, false);
    }

    pub fn hasIdleWork(self: *const World) bool {
        if (self.recovery) |q| if (q.state.left > 0) return true;
        for (self.forests) |forest| if (forest.explosion != null) return true;
        if (self.economy.hasDrops() or self.supplies.items.len != 0 or self.carpet != null) return true;
        for (self.aircraft) |state| if (state.jump != null) return true;
        for (self.shots.items) |shot| if (self.attack(shot.attack).absolute_age) return true;
        return false;
    }

    pub fn idle(self: *World, end: u32) !void {
        var flying = false;
        for (self.data.aircraft) |a| if (a.delivery != null) {
            flying = true;
            break;
        };
        while (self.tick < end and !self.rebind) {
            if (!flying and self.blades.len == 0 and !self.hasIdleWork()) {
                self.tick = end;
                break;
            }
            self.tick += 1;
            self.economy.staging = true;
            defer self.economy.settle(self);
            if (self.recovery) |*q| q.advance(self);
            if (flying) @import("../towers/air/redeploy.zig").idle(self);
            for (self.data.forests, self.forests) |*setup, *forest| try forest.explode(self, setup);
            for (self.aircraft, self.data.aircraft) |*state, cfg| if (state.jump != null) {
                @import("../towers/air/jet.zig").jump(state, cfg);
            };
            if (self.economy.hasDrops()) self.economy.collect(self, true);
            if (self.supplies.items.len != 0) try @import("../economy/resupply.zig").advance(self);
            for (self.blades) |*entry| try entry.advance(self);
            try self.flyover();
            if (self.shots.items.len != 0) {
                try self.collisionsPass(true);
                for (self.shots.items, 0..) |*shot, i| {
                    if (!shot.travel_due) continue;
                    try shot.travel(self);
                    self.record(.travel, shot, i, null, null, null);
                }
                try self.finishTravel();
            }
        }
    }

    fn flyover(self: *World) !void {
        if (self.carpet) |*run| {
            if (try run.advance(self)) self.carpet = null;
            try self.flush();
        }
    }

    const Scheduled = struct {
        first: usize,
        cursor: usize,
    };

    // Path.Process (12af4b0) has already published its target proxies.
    // Reserve factory positions before weapons and periodic damage can
    // split a survivor. Zero HP keeps these entries out of live queries
    // until the end of the locked process pass (bf99d0).
    fn reserveWave(self: *World) !Scheduled {
        const pending = Scheduled{ .first = self.bloons.items.len, .cursor = self.cursor };
        while (self.cursor < self.data.schedule.len) : (self.cursor += 1) {
            const event = self.data.schedule[self.cursor];
            if (event.frame > self.frame) break;
            if (self.bloons.items.len >= model.max_entities) return error.TooManyBloons;
            var b = Bloon.spawn(self, event);
            b.hp = 0;
            if (self.overlap) |flow| b.wave = flow.spawned;
            try self.bloons.append(self.alloc, b);
        }
        return pending;
    }

    fn combat(self: *World) !Scheduled {
        if (self.idols.len != 0) try @import("../towers/abilities/idol.zig").advance(self);
        if (self.wards.items.len != 0) @import("../towers/abilities/ward.zig").expire(self);
        if (self.hexes.items.len != 0) try @import("../towers/heroes/hex.zig").advance(self);
        if (self.rods.items.len != 0 or self.gust_until > self.clock or self.charged_until > self.clock) try @import("../towers/sky.zig").advance(self);
        if (self.dragging) try @import("../towers/shark.zig").advance(self);
        for (self.data.forests, self.forests) |*s, *forest| try forest.update(self, s);
        var index: usize = 0;
        while (index < self.bloons.items.len) : (index += 1) {
            if (self.bloons.items[index].tombstone_frames != 0) {
                self.bloons.items[index].advanceTombstone(self);
                continue;
            }
            if (self.bloons.items[index].psi) |held| {
                if (held.end <= self.clock) try held.finish(self, index);
                continue;
            }
            if (self.bloons.items[index].barrage) |*barrage| try barrage.update(self, index);
            if (self.bloons.items[index].effects.len != 0) try status.update(self, index, self.bloons.items[index].elapsed, .combat);
        }
        if (self.spikes) |*s| if (try s.advance(self)) {
            self.spikes = null;
        };
        try self.flyover();
        if (self.strike) |*c| if (try c.advance(self)) {
            self.strike = null;
        };
        if (self.single_out) |*c| if (try c.advance(self)) {
            self.single_out = null;
        };
        if (self.magus) |*s| s.advance(self.clock);
        if (self.corvus) |*manager| try manager.advance(self);
        try self.collisionsPass(false);
        // The first proxy must reflect collision survivors. Otherwise two
        // survivors in one 7-unit bracket can tie behind a destroyed leader.
        if (self.data.firing > 0) self.targets.begin(Bloon, model.Layer, self.bloons.items, self.factoryOrder(), self.data.layers, self.data.paths);
        const pending = try self.reserveWave();
        if (self.hooks) |*hooks| try hooks.advance(self);
        if (self.map_actor) |actor| try actor.advance(self);
        self.child_turns.clearRetainingCapacity();
        weapons: for (self.weapon_order.slots) |i| {
            const cycle = &self.cycles[i];
            const w = &self.data.weapons[i];
            if (w.muted_until > self.clock or self.tick < w.not_before) continue;
            if (self.boss.actors.items.len != 0 and self.boss.stunned(w.owner, self.clock)) continue;
            if (self.strike) |c| if (c.owner == w.owner) continue;
            if (self.single_out) |c| if (c.owner == w.owner) continue;
            if (cycle.bird) |*bird| {
                try bird.advance(self, @intCast(i));
                continue;
            }
            if (w.marks) {
                for (self.sequences) |s| if (s.owner == w.owner and s.phase < s.count) continue :weapons;
            }
            // FireFromAirUnit.EmitPosition/EmitRotation (f9c9e0/f9caf0)
            // read the live transform. The path controller's weapon runs
            // before PathMovement.Process (10a57a0), including at placement.
            const path_controller = w.controller and w.air != model.none and self.data.aircraft[w.air].plane != null;
            defer if (path_controller) self.aircraft[w.air].advance(self, w.*);
            // TowerCreateTower registers the permanent flyer during
            // the first pass, after the path has reserved its wave.
            // It can therefore fire after an older bloon has moved.
            if (w.air != model.none and self.data.aircraft[w.air].circle != null and
                @import("../towers/subtower.zig").Phoenix.owns(w.*))
            {
                if (cycle.child_spawn == null)
                    cycle.child_spawn = .{ .bloon = self.next_bloon, .shot = self.next_shot };
                try self.child_turns.append(self.alloc, i);
                continue;
            }
            if (w.controller and w.air != model.none and !path_controller) {
                self.aircraft[w.air].advance(self, w.*);
                if (self.gunners.len != 0) @import("../towers/air/door_gunner.zig").follow(self, w.air);
            }
            if (w.air != model.none and self.data.aircraft[w.air].delivery != null) {
                if (w.controller) @import("../towers/air/redeploy.zig").move(self, w.air);
                // Door Gunner and Deploy pass ignoreTargeting=false to
                // HeliMovement.SetCustomMovement (10587d0).
                if (!@import("../towers/air/door_gunner.zig").controls(self, w.air)) continue;
            }
            if (w.air != model.none and (self.aircraft[w.air].parked or self.data.aircraft[w.air].retreat != null)) continue;
            if (w.shove) |q| if (self.clock >= cycle.shove_due) {
                if (q.apply(self, w.*)) cycle.shove_due = self.clock +| 30;
            };
            if (w.scrapper != model.none) {
                const state = &self.scrappers[w.scrapper];
                if (w.controller) try state.advance(self, &self.data.scrappers[w.scrapper]);
                if (state.paused) continue;
            }
            try cycle.advance(self, @intCast(i), null);
            if (w.sky != null and w.sky.?.winter != null) @import("../towers/sky.zig").updateWinter(self, @intCast(i));
            if (w.controller and w.momentum != model.none) {
                // DamageBasedAttackSpeed.UpdateRate (1045880) replaces
                // the shared mutator only when the stack count changes.
                const m = &self.momentum[w.momentum];
                const old = m.stacks;
                m.advance();
                if (old != m.stacks) {
                    for (self.data.weapons, self.cycles) |other, *reload| {
                        if (other.momentum == w.momentum) reload.refreshRate(self, other);
                    }
                }
            }
        }
        if (self.data.streams) |s| try s.advance(self);
        if (self.check_psi) @import("../towers/heroes/psi.zig").cap(self);
        return pending;
    }

    fn leak(self: *World, i: usize) !void {
        const b = &self.bloons.items[i];
        if (b.encounter != model.none and @import("../boss/runtime.zig").leaked(self, b)) return;
        var layer = self.bloons.items[i].layer;
        if (self.data.passives.len != 0 and self.data.layers[layer].leak > 0) {
            // Bloon.Leaked dispatches the pre-loss hook while this bloon
            // remains damageable, then evaluates the surviving layer again.
            if (!ability.blocks(self, layer)) {
                try ability.trigger(self, .pre);
                if (self.bloons.items[i].hp == 0) return;
                layer = self.bloons.items[i].layer;
            }
            if (ability.blocks(self, layer)) {
                self.bloons.items[i].hp = 0;
                return;
            }
        }
        const reduction = @import("../bloons/leak.zig").check(self, &self.bloons.items[i]) orelse return;
        self.bloons.items[i].hp = 0;
        self.leaked = true;
        @import("../towers/air/hover.zig").leaked(self);
        var loss = @import("../towers/heroes/vigilante.zig").damage(self, &self.data.layers[layer]);
        for (self.bloons.items[i].effects) |entry| loss *= self.data.effects[entry.spec].leak_multiplier;
        const damage: f64 = if (loss > 0) @max(1, loss * reduction) else 0;
        const lives_before = self.lives;
        const lost = if (self.corvus) |*manager| manager.spells.absorb(manager.book, damage) else damage;
        const absorbed = @min(lost, self.shield);
        // Simulation.TakeDamage (bfbe40) consumes normal shield first.
        self.shield -= absorbed;
        self.extra_shield = @min(self.extra_shield, self.shield);
        self.lives = @max(0, self.lives - (lost - absorbed));
        if (self.recovery) |*q| q.lost(self, lives_before - self.lives);
        if (damage > 0 and self.vigilantes.len != 0) @import("../towers/heroes/vigilante.zig").lost(self, &self.bloons.items[i]);
        if (self.data.passives.len != 0 and damage > 0) {
            try ability.trigger(self, .leak);
            try ability.trigger(self, .lost);
        }
    }

    fn compactBloons(world: *World) !factory_order.Remap {
        const first = for (world.bloons.items, 0..) |*b, i| {
            if (b.hp == 0 and b.tombstone_frames == 0) break i;
        } else return .{};
        // Towers and leaks can remove an arc's target after travel.
        // Resolve those events before overwriting the final positions.
        for (world.shots.items) |*shot| {
            shot.motion.emission_target.beforeCompact(world);
            if (shot.target == 0 or shot.motion.landed) continue;
            if (world.attack(shot.attack).arrival) |arc| arc.updateTarget(world, shot, false);
        }
        for (world.cycles) |*cycle| cycle.pending_target.beforeCompact(world);
        return world.factory.compact(world.alloc, &world.bloons, first);
    }

    pub fn flushBloons(world: *World, round_end: bool) !void {
        if (!round_end and world.tick / 60 == world.factory.epoch) return;
        for (world.cycles) |*cycle| cycle.pending_target.beforeFlush(world);
        for (world.shots.items) |*shot| shot.motion.emission_target.beforeFlush(world);
        const reuse = if (round_end)
            try world.factory.flush(world.alloc, world.bloons.items.len, true)
        else
            try world.factory.begin(world.alloc, world.tick, world.bloons.items.len);
        world.collisions.recycle(reuse);
        for (world.cycles) |*cycle| cycle.pending_target.recycle(reuse, world.factory.pool_size);
        for (world.shots.items) |*shot| shot.motion.emission_target.recycle(reuse, world.factory.pool_size);
    }

    fn moveBefore(self: *World, start: usize, process_end: u32) !usize {
        var i = start;
        while (i < self.bloons.items.len) : (i += 1) {
            // Simulation.Simulate (bf99d0) locks the process list for
            // the tick. A degraded parent keeps its turn. New siblings
            // enter the factory now but first move on the next tick.
            const id = self.bloons.items[i].id;
            if (id >= process_end) break;
            try status.runBefore(self, .bloon, id);
            const b = &self.bloons.items[i];
            if (b.hp == 0) continue;
            if (b.knock) |q| {
                // KnockOutOfBounds.Process (12fc290) tests the current
                // position before moving, so damage follows the exit tick.
                if (@abs(b.pos.x) > 150 or @abs(b.pos.y) > 116) {
                    b.knock = null;
                    try @import("../combat/damage.zig").degrade(self, null, i, q.attack, q.slot, 1_000_000_000, &.{});
                } else b.pos = b.pos.add(q.step);
                continue;
            }
            const elapsed = b.elapsed;
            if (b.effects.len != 0) try status.update(self, i, elapsed + 1, .before_move);
            if (!try b.move(self)) {
                try self.leak(i);
            } else if (b.effects.len != 0 and b.psi == null) {
                // Mutable.ProcessMute (1276ef0) consumes this turn before
                // the periodic delegate runs. An expired dot cannot get
                // another full interval on the following turn.
                try status.update(self, i, elapsed + 1, .after_move);
            }
            self.record(.movement, null, i, i, null, null);
        }
        return i;
    }

    fn childrenBefore(self: *World, next: *usize, cursor: *usize, process_end: u32, shot_id: u32) !void {
        while (next.* < self.child_turns.items.len) : (next.* += 1) {
            const i = self.child_turns.items[next.*];
            const cycle = &self.cycles[i];
            const registered = cycle.child_spawn.?;
            if (registered.shot > shot_id) break;
            cursor.* = try self.moveBefore(cursor.*, @min(process_end, registered.bloon));
            const slot = self.data.weapons[i];
            const wing = &self.aircraft[slot.air];
            if (slot.controller) wing.advance(self, slot);
            if (!wing.parked) try cycle.advance(self, i, null);
        }
    }

    // Sentries register during projectile travel. Their first process
    // callback runs next tick, after the actors already present at birth.
    fn sentriesBefore(self: *World, next: *usize, end: usize, cursor: *usize, process_end: u32, shot_id: u32) !void {
        while (next.* < end) : (next.* += 1) {
            const unit = &self.sentries.items[next.*];
            if (unit.next_shot > shot_id) break;
            cursor.* = try self.moveBefore(cursor.*, @min(process_end, unit.next_bloon));
            try unit.advance(self);
        }
    }

    fn move(self: *World, process_end: u32, pending: Scheduled) !void {
        const sentry_end = self.sentries.items.len;
        var next_sentry: usize = 0;
        // Merge the two creation-ordered streams. Earlier bloons have
        // already moved when a seeker filters and turns. Keep the old
        // path brackets only on ticks that actually require a search.
        var cursor: usize = 0;
        var next_child: usize = 0;
        {
            self.brackets.clearRetainingCapacity();
            const late_attacks = sentry_end != 0 or self.child_turns.items.len != 0;
            const needs_segments = late_attacks or for (self.shots.items) |*shot| {
                if (shot.pierce <= 0) continue;
                const a = self.attack(shot.attack);
                // A collision can query this segment list before the
                // following tick's Path.Process rebuilds it.
                if (a.sky.len != 0) break true;
                if (!shot.travel_due) continue;
                if (a.lightning == null and shot.motion.bounce_due == null) {
                    const seek = a.seek orelse continue;
                    if (shot.elapsed + 1 < shot.motion.search_at or seek.delay != 0) continue;
                }
                break true;
            } else false;
            if (needs_segments) {
                try self.brackets.resize(self.alloc, self.bloons.items.len);
                for (self.brackets.items, self.bloons.items) |*q, *b| q.* = .{ .path = b.path, .distance = b.distance };
                if (late_attacks) self.targets.segments = self.brackets.items;
            }
            const end = self.shots.items.len;
            for (0..end) |i| {
                const shot = &self.shots.items[i];
                if (!shot.travel_due) continue;
                const id = shot.id;
                const limit = shot.next_bloon_at_emit;
                if (next_child < self.child_turns.items.len)
                    try self.childrenBefore(&next_child, &cursor, process_end, id);
                if (next_sentry < sentry_end)
                    try self.sentriesBefore(&next_sentry, sentry_end, &cursor, process_end, id);
                cursor = try self.moveBefore(cursor, @min(process_end, limit));
                try status.runBefore(self, .shot, id);
                // ArriveAtTarget.OnBloonDestroyEvent (facb50) can
                // replace the endpoint during an older damage callback.
                // Process travel only after those callbacks have run.
                const current = &self.shots.items[i];
                try current.travel(self);
                self.record(.travel, current, i, null, null, null);
                if (current.pierce <= 0 or current.ttl == 0) continue;
                const seek = self.attack(current.attack).seek orelse continue;
                if (seek.deferred()) seek.process(self, current, self.brackets.items);
            }
        }
        if (next_child < self.child_turns.items.len)
            try self.childrenBefore(&next_child, &cursor, process_end, model.none);
        if (next_sentry < sentry_end)
            try self.sentriesBefore(&next_sentry, sentry_end, &cursor, process_end, model.none);
        if (sentry_end > 0) @import("../towers/sentry.zig").compact(self);
        self.targets.segments = &.{};
        self.targets.count = null;
        _ = try self.moveBefore(cursor, process_end);
        try status.runBefore(self, .end, 0);
        // LayersExhaused can emit a projectile even when the last
        // existing projectile has already moved. Publish it this tick.
        try self.finishTravel();
        if (self.lives > 0) {
            for (self.data.schedule[pending.cursor..self.cursor], pending.first..) |event, i| {
                self.bloons.items[i].hp = event.hp;
                try self.onSpawn(i);
            }
        }
        // A later leak can destroy earlier survivors in this same pass.
        const remap = try self.compactBloons();
        self.collisions.remap(remap);
        if (remap.first < self.brackets.items.len) {
            var kept: usize = remap.first;
            for (self.brackets.items[remap.first..], remap.first..) |segment, old| {
                const index = remap.translate(@intCast(old));
                if (index == model.none) continue;
                self.brackets.items[index] = segment;
                kept = index + 1;
            }
            self.brackets.items.len = kept;
        }
    }

    pub fn onSpawn(self: *World, index: usize) !void {
        // PreEmptiveStrikeLauncher.OnBloonEnterTrack (10ab230). Children
        // created during damage do not receive a second entry event.
        const b = &self.bloons.items[index];
        self.record(.spawn, null, index, index, null, null);
        if (self.data.encounters.len != 0) try @import("../boss/runtime.zig").enter(self, b);
        for (self.benjamin) |entry| entry.spawn(self, b);
        if (self.preemptive and !b.invulnerable) {
            for (self.data.weapons[0..self.data.firing], 0..) |slot, i| {
                if (slot.preemptive == model.none or slot.muted_until > self.clock or self.tick < slot.not_before) continue;
                if (self.boss.actors.items.len != 0 and self.boss.stunned(slot.owner, self.clock)) continue;
                if (self.strike) |c| if (c.owner == slot.owner) continue;
                if (!slot.preemptive_all and !self.data.layers[b.layer].moab) continue;
                const a = self.attack(slot.preemptive);
                try self.addShot(.{
                    .id = self.next_shot,
                    .weapon = @intCast(i),
                    .attack = slot.preemptive,
                    .pos = b.pos,
                    .origin = b.pos,
                    .height = b.height(self),
                    .dir = .{ .y = 1 },
                    .ttl = a.duration(&self.rng),
                    .pierce = a.pierce,
                    .step = a.step,
                    .radius = a.radius,
                    .target = b.id,
                });
                self.next_shot += 1;
            }
        }
        for (self.shots.items) |*shot| {
            const a = self.attack(shot.attack);
            const health = a.health orelse continue;
            if (!health.spawn_only or shot.pierce == 0) continue;
            const enemy = &self.bloons.items[index];
            const layer = self.data.layers[enemy.layer];
            if (health.tags != 0 and health.tags & layer.tags == 0) continue;
            if (!a.collision.allows(layer, enemy, self)) continue;
            try @import("../combat/damage.zig").strikeAt(self, shot, index, true);
            if (self.bloons.items[index].hp == 0) break;
        }
    }

    pub fn advance(self: *World) !void {
        if (!self.active) return error.InactiveRound;
        if (self.tick == 0x7fffffff or self.frame == model.max_frames) return error.ClockLimit;
        self.tick += 1;
        self.frame += 1;
        self.economy.staging = true;
        self.fires.clearRetainingCapacity();
        try self.flushBloons(false);
        const process_end = self.next_bloon;
        for (self.data.allies) |*ally| ally.advance();
        // Active simulation time advances even with no active abilities.
        // A Temple's launch delay and grants share this clock.
        self.clock += 1;
        if (self.boss.actors.items.len != 0) try @import("../boss/runtime.zig").advance(self);
        if (self.primordial) |*s| if (!s.advance(self)) {
            self.primordial = null;
            self.rebind = true;
        };
        if (self.recovery) |*q| q.advance(self);
        if (self.timers.len != 0 or self.data.early != 0) try ability.advance(self);
        if (self.data.economy.farms.len != 0 or self.economy.pickups.items.len != 0) try self.economy.advance(self);
        for (self.blades) |*entry| try entry.advance(self);
        if (self.supplies.items.len != 0) try @import("../economy/resupply.zig").advance(self);
        for (self.squadrons) |*s| s.advance(self);
        const pending = try self.combat();
        try self.move(process_end, pending);
        self.fire_count += self.fires.items.len;
        self.economy.settle(self);
        if (self.lives > 0) {
            if (self.overlap) |flow| {
                if (flow.scan(self)) self.rebind = true;
                return;
            }
            if (self.cursor < self.data.schedule.len or self.bloons.items.len != 0) return;
            if (self.boss.batches.items.len != 0) return;
            if (self.dragging and @import("../towers/shark.zig").blocksRound(self)) return;
            for (self.shots.items) |p| if (p.motion.hook) |hook| {
                if (hook.returning) return;
            };
        }
        self.active = false;
        if (self.lives > 0) {
            try ability.trigger(self, .end);
            self.economy.finish(self);
        }
    }
};
