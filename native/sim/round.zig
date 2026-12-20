//! Round execution in simulation process order.
const flight = @import("../combat/flight.zig");
const bloon = @import("../bloons/bloon.zig");
const economy = @import("../economy/economy.zig");
const air = @import("../towers/air/air.zig");
const weapon = @import("../towers/weapon.zig");
const boss_runtime = @import("../boss/runtime.zig");
const Match = @import("match.zig").Match;
const Leashed = @import("binding.zig").Leashed;
const World = @import("world.zig").World;
const model = @import("../catalog/model.zig");
const projectile = @import("../combat/projectile.zig");
const Shot = projectile.Shot;
const Bloon = bloon.Bloon;
const ProcessList = @import("process.zig").ProcessList;
const factory_order = @import("factory.zig");
const ability = @import("../towers/abilities/ability.zig");
const status = @import("../bloons/status.zig");

// Age.OnRoundPassed (fac060) and Age.Process (fac3f0) separately
// govern survival across a boundary and which clock consumes lifetime.
fn collisionsPass(self: *World, comptime between_rounds: bool) !void {
    // CollisionChecker.Process (1271b20) enumerates the projectile
    // factory. Travel delegates still run in creation order.
    try self.shot_factory.shots(self.alloc, self.shots.items, self.tick, false);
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
        if (self.events != null) self.record(.collision, shot, index, null, null, null);
        try projectile.checkCollisions(shot, self);
    }
    try self.collisions.beginFill(self.alloc, self.bloons.items.len);
    // Fill and Path.Process traverse the same live factory order. Farm
    // pickups can intervene, so retain the separate snapshot in that case.
    if (!between_rounds and self.data.firing > 0 and self.economy.pickups.items.len == 0) {
        try beginTargets(self, &self.collisions);
    } else {
        var actors = self.factoryOrder();
        while (actors.next()) |i| {
            const b = &self.bloons.items[i];
            if (b.hp != 0) self.collisions.addSlot(i, actors.slot, b.pos, self.data.layers[b.layer].radius);
        }
    }
    // Contact callbacks have already emitted their children. Publish
    // them after the factory iterator closes, before weapon emissions.
    try self.flush();
    if (self.boss.actors.items.len != 0) {
        try @import("../boss/storm.zig").projectiles(self);
        try self.flush();
    }
}

// Only entries visited by the collision pass have travel_due set.
// ArriveAtTarget.Process (face00) expires the parent on its own turn,
// after the pre-existing weapons. Its children join the next pass.
fn finishTravel(self: *World) !void {
    const index = &self.process_list.shots;
    const unique = index.count == self.shots.items.len;
    var count: usize = 0;
    for (self.shots.items, 0..) |*shot, i| {
        // CarryProjectile.OnDestroy (1320a10) also cancels an icicle
        // attached and stripped by the very same damage event. A new
        // projectile has no travel turn on which to notice this.
        const attached = shot.straight or if (shot.carrier) |host| Shot.carrierBloon(self, host) != null else true;
        if (attached and shot.ttl > 0 and (shot.shred_hit or shot.pierce > 0 or self.attack(shot.attack).value(.keep_empty))) {
            if (i != count) {
                self.shots.items[count] = shot.*;
                if (unique) index.move(shot.id, count);
            }
            count += 1;
        } else if (unique) index.remove(shot.id);
    }
    self.shots.items.len = count;
    if (!unique) try index.reset(self.alloc, self.shots.items);
    try self.flush();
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
        if (!flying and self.blades.len == 0 and !hasIdleWork(self)) {
            self.tick = end;
            break;
        }
        self.tick += 1;
        if (self.tick % 60 == 0) try self.process_list.flush(self);
        self.process_list.lock();
        self.economy.staging = true;
        defer self.economy.settle(self);
        if (self.recovery) |*q| @import("../bloons/leak.zig").advance(q, self);
        if (flying) @import("../towers/air/redeploy.zig").idle(self);
        for (self.data.forests, self.forests) |*setup, *forest| try @import("../towers/forest.zig").explode(forest, self, setup);
        for (self.aircraft, self.data.aircraft) |*state, cfg| if (state.jump != null) {
            @import("../towers/air/jet.zig").jump(state, cfg);
        };
        if (self.economy.hasDrops()) economy.collect(&self.economy, self, .idle);
        if (self.supplies.items.len != 0) try @import("../economy/resupply.zig").advance(self);
        for (self.blades) |*entry| try @import("../towers/abilities/blades.zig").advance(entry, self);
        try flyover(self);
        if (self.shots.items.len != 0) {
            try collisionsPass(self, true);
            try process(self, true);
            try finishTravel(self);
        }
        try self.process_list.unlock();
    }
}

fn flyover(self: *World) !void {
    if (self.carpet) |*run| {
        if (try @import("../towers/air/carpet.zig").advance(run, self)) self.carpet = null;
        try self.flush();
    }
}

const Scheduled = struct {
    first: usize,
    child_weapons: bool = false,
    cursor: usize,
    damaged: @import("std").ArrayList(struct { index: usize, hp: u32 }) = .empty,
};

// Path.Process (12af4b0) has already published its target proxies.
// Reserve factory positions before weapons and periodic damage can
// split a survivor. Zero HP keeps these entries out of live queries
// until the end of the locked process pass (bf99d0).
fn reserveWave(self: *World) !Scheduled {
    var pending = Scheduled{ .first = self.bloons.items.len, .cursor = self.cursor };
    while (self.cursor < self.data.schedule.len) : (self.cursor += 1) {
        const event = self.data.schedule[self.cursor];
        if (event.frame > self.frame) break;
        if (self.bloons.items.len >= model.max_entities) return error.TooManyBloons;
        var b = bloon.spawn(self, event);
        if (self.overlap) |flow| b.wave = flow.spawned;
        try self.addBloon(b);
        const index = self.bloons.items.len - 1;
        // Spawner.Emit (12b2220) calls BloonManager.BloonSpawned (13099d0)
        // before travel can expire DamagePercentOfMax (fdbc40).
        try self.targets.charges.spawn(self, index, b.id, null);
        try damageOnSpawn(self, index);
        if (self.forests.len != 0) try @import("../towers/forest.zig").registerSpawn(self, &self.bloons.items[index]);
        const hp = self.bloons.items[index].hp;
        if (hp != event.hp) try pending.damaged.append(self.alloc, .{ .index = index, .hp = hp });
        self.bloons.items[index].hp = 0;
    }
    return pending;
}

fn beginTargets(self: *World, grid: ?*@import("../combat/grid.zig").Grid) !void {
    const static = self.cached and self.data.firing > 1 and self.hooks == null and self.map_actor == null and self.data.early == 0;
    try self.targets.begin(Bloon, model.Layer, self.bloons.items, self.factoryOrder(), self.data.layers, self.data.paths, if (static) self.caches else &.{}, self.alloc, grid);
}

fn advanceMomentum(self: *World, w: *const model.Weapon) void {
    if (w.controller and w.momentum != model.none) {
        // DamageBasedAttackSpeed.UpdateRate (1045880) replaces
        // the shared mutator only when the stack count changes.
        const m = &self.momentum[w.momentum];
        const old = m.stacks;
        m.advance();
        if (old != m.stacks) {
            for (self.data.weapons, self.cycles) |other, *reload| {
                if (other.momentum == w.momentum) {
                    const waiting = reload.ready > self.tick;
                    weapon.refreshRate(reload, self, other);
                    // BurstWeaponIncreasingArcBehavior.Process (f91c90)
                    // could not queue an override on the previous tick.
                    if (waiting and w.sky != null and reload.clip != 0) reload.ready = @max(reload.ready, self.tick);
                }
            }
        }
    }
}

fn combat(self: *World, bound: ?*const Match) !Scheduled {
    if (self.idols.len != 0) try @import("../towers/abilities/idol.zig").advance(self);
    if (self.wards.items.len != 0) @import("../towers/abilities/ward.zig").expire(self);
    if (self.hexes.items.len != 0) try @import("../towers/heroes/hex.zig").advance(self);
    if (self.rods.items.len != 0 or self.gust_until > self.clock or self.charged_until > self.clock) try @import("../towers/sky.zig").advance(self);
    if (self.dragging) try @import("../towers/shark.zig").advance(self);
    var index: usize = 0;
    while (index < self.bloons.items.len) : (index += 1) {
        if (self.bloons.items[index].tombstone_frames != 0) {
            bloon.advanceTombstone(&self.bloons.items[index], self);
            continue;
        }
        if (self.bloons.items[index].psi != null) continue;
        if (self.bloons.items[index].effects.len != 0) try status.update(self, index, self.bloons.items[index].elapsed, .combat);
    }
    if (self.spikes) |*s| if (try @import("../towers/abilities/spikeageddon.zig").advance(s, self)) {
        self.spikes = null;
    };
    try flyover(self);
    if (self.strike) |*c| if (try @import("../towers/abilities/final_strike.zig").advance(c, self)) {
        self.strike = null;
    };
    if (self.single_out) |*c| if (try @import("../towers/sniper.zig").advance(c, self)) {
        self.single_out = null;
    };
    if (self.magus) |*s| s.advance(self.clock);
    try collisionsPass(self, false);
    if (self.economy.pickups.items.len != 0 and self.shots.items.len != 0) {
        try self.process_list.syncShots(self.shots.items);
        economy.collect(&self.economy, self, .farm);
    }
    if (self.data.firing > 0 and self.targets.count == null) try beginTargets(self, null);
    var pending = try reserveWave(self);
    // Spawner.Process (12b3e60) calls OnRoundEmissionEnd (bf4fc0)
    // before the weapons process this tick. Weapon.RoundStart (f42b30)
    // clears missedRate, leaving lastEmission and fractionalPierce intact.
    if (self.overlap) |flow| {
        if (self.cursor == self.data.schedule.len and flow.spawned < flow.last) {
            for (self.cycles[0..self.data.firing]) |*cycle| cycle.fraction = 0;
            for (self.sentries.items) |*s| s.fraction = 0;
        }
    }
    if (self.hooks) |*hooks| try @import("../towers/grapple.zig").advanceManager(hooks, self);
    if (self.map_actor) |actor| try @import("../maps/map_actor.zig").advance(actor, self);
    if (self.frame == 1) {
        try @import("../towers/supply.zig").roundSet(self);
        if (bound) |m| try m.roundTracks(self);
    }
    var farm: usize = 0;
    weapons: for (self.weapon_order.slots) |i| {
        const cycle = &self.cycles[i];
        if (cycle.child != .absent) cycle.child = .paused;
        const w = &self.data.weapons[i];

        // An ArcWeapon replaces the original Weapon after the
        // DamageBasedAttackSpeed.Process (10457c0) registration.
        const arc = w.sky != null and self.attack(w.attack).has(.arrival);
        if (arc) advanceMomentum(self, w);
        if (farm < self.economy.production.len and i >= self.data.early) try economy.produceBefore(self, &farm, w.owner);
        // A special controller or an emission can move, split, or lift a
        // target before the next weapon. Only share the read-only prefix.
        if (self.targets.range.enabled and (self.fires.items.len != 0 or cycle.bird != null or
            w.air != model.none or w.scrapper != model.none or w.shove != null or w.sky != null or
            w.activation != null or cycle.delayed != null)) self.targets.range.enabled = false;
        if (i < self.data.early) {
            try ability.fireSlot(self, i);
            continue;
        }
        if (w.muted_until > self.clock) {
            // AirUnit keeps following its route during the second sacrifice.
            if (w.air != model.none and w.controller and (cycle.companion.born orelse model.none) < self.tick and
                self.data.aircraft[w.air].plane != null) air.advance(&self.aircraft[w.air], self, w.*);
            continue;
        }
        if (self.tick < w.not_before) {
            // PathMovement.Process (10a57a0) keeps its own process slot
            // while ParagonTower.Process (10833a0) blocks the weapons.
            if (w.controller and w.air != model.none and self.data.aircraft[w.air].plane != null and
                (cycle.companion.born == null or cycle.companion.born.? < self.tick))
                air.advance(&self.aircraft[w.air], self, w.*);
            const a = self.attack(w.attack);
            if (a.has(.supply)) try @import("../towers/supply.zig").prepare(&cycle.dispenser, self, w.*, a, i);
            if (bound) |m| if (a.has(.spin)) {
                const tower = m.tower(w.owner) orelse continue;
                if (tower.paragon != null)
                    try weapon.formingSpin(cycle, self, i, self.tick == tower.changed +| 1);
            };
            continue;
        }
        if (self.boss.actors.items.len != 0 and self.boss.stunned(w.owner, self.clock)) continue;
        if (self.strike) |c| if (c.owner == w.owner) continue;
        if (self.single_out) |c| if (c.owner == w.owner) continue;
        if (cycle.ordinary and cycle.pending == null and cycle.delayed == null and
            self.rabbit == null and self.corvus == null)
        {
            if (self.tick < cycle.ready or self.tick < cycle.psi_ready) continue;
            if (self.targets.coverage.misses(i) or
                (self.targets.range.enabled and !self.targets.range.overlaps(w.pos, self.attack(w.attack).reach)))
            {
                cycle.initialized = true;
                cycle.pending_target = .{};
                cycle.had_valid_target = false;
                continue;
            }
        }
        if (cycle.bird) |*bird| {
            try @import("../towers/falcon.zig").advance(bird, self, @intCast(i));
            continue;
        }
        if (w.marks) {
            for (self.sequences) |s| if (s.owner == w.owner and s.phase < s.count) continue :weapons;
        }
        // FireFromAirUnit.EmitPosition/EmitRotation (f9c9e0/f9caf0)
        // read the live transform. The controller fires before path
        // or target-facing heli movement, then sibling weapons fire.
        if (w.air != model.none and w.controller and (self.data.aircraft[w.air].drone != null or (w.slot == @import("../towers/subtower.zig").Phoenix.slot and self.data.aircraft[w.air].plane != null))) {
            if (try @import("../towers/air/drones.zig").initialize(self, i)) continue;
        }
        const reinforcement = w.air != model.none and self.data.aircraft[w.air].reinforcement;
        const path_controller = w.controller and w.air != model.none and !reinforcement and (self.data.aircraft[w.air].plane != null or (w.slot == 0 and self.data.aircraft[w.air].hover != null) or self.attack(w.attack).has(.rotate_air_unit));
        if (path_controller and (cycle.companion.born orelse 0) > self.tick) continue;

        defer if (path_controller and (cycle.child == .absent or cycle.companion.born == null)) {
            air.advance(&self.aircraft[w.air], self, w.*);
            if (self.gunners.len != 0 and @import("../towers/air/door_gunner.zig").controls(self, w.air)) {
                @import("../towers/air/door_gunner.zig").follow(self, w.air);
                @import("../towers/air/redeploy.zig").move(self, w.air);
            }
        };
        // TowerCreateTower registers the permanent flyer during the
        // first pass. Mid-round purchases already have a process slot.
        const new_spectre = path_controller and cycle.companion.born == self.tick and
            w.slot >= @import("../towers/temple.zig").fleet_base and w.slot < @import("../towers/subtower.zig").Phoenix.slot;
        if (new_spectre) {
            const temple = @import("../towers/temple.zig");
            try temple.registerLauncher(self, w.owner);
            cycle.companion.pops = try temple.inheritedPops(self, w.owner);
        }
        const dark_phoenix = w.orbit != null and self.attack(w.attack).value(.magus) == .phoenix;
        if (cycle.child != .absent or new_spectre or dark_phoenix or (w.air != model.none and self.data.aircraft[w.air].circle != null and
            @import("../towers/subtower.zig").Phoenix.owns(w.*)))
        {
            if (cycle.child == .absent) try self.process_list.register(.{ .child_weapon = i });
            cycle.child = .ready;
            pending.child_weapons = true;
            continue;
        }
        // The child tower's attacks use the same AirUnit transform
        // (f9c9e0, f9caf0) before HeliMovement.Process (10581b0).
        defer if (reinforcement and (i + 1 == self.data.firing or self.data.weapons[i + 1].air != w.air)) air.advance(&self.aircraft[w.air], self, w.*);
        if (w.controller and w.air != model.none and !path_controller and !reinforcement) {
            air.advance(&self.aircraft[w.air], self, w.*);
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
            if (@import("../towers/air/comanche.zig").apply(q, self, w.*)) cycle.shove_due = self.clock +| 30;
        };
        if (w.scrapper != model.none) {
            const state = &self.scrappers[w.scrapper];
            if (w.controller) try @import("../towers/scrapper.zig").advance(state, self, &self.data.scrappers[w.scrapper]);
            if (state.paused and w.controller) continue;
        }
        const winding = cycle.pending != null;
        try weapon.advance(cycle, self, @intCast(i), null);
        if (w.marks) try @import("../towers/timing.zig").sampleZone(self, w.*);
        if (w.controller and self.timers.len != 0) if (bound) |match| match.prepareTracks(self, w.owner);
        if (!winding and cycle.pending != null) if (bound) |match| {
            // The dinosaur consumes a synced draw when Weapon.Process
            // (f41f80) starts its attack animation, before SpawnDart.
            if (Leashed.get(match, w)) |child| {
                if (child.path == 1) _ = self.rng.next();
            }
        };
        if (w.sky != null and w.sky.?.winter != null) @import("../towers/sky.zig").updateWinter(self, @intCast(i));
        if (!arc) advanceMomentum(self, w);
    }
    for (self.data.forests, self.forests) |*s, *forest| {
        if (s.areas.len == 1) continue;
        const plant = if (bound) |match| match.tower(self.data.weapons[s.slot].owner).?.forest else null;
        try @import("../towers/forest.zig").process(forest, self, s, if (plant) |p| p.zones_after_growth else false, null);
    }
    self.process_list.forest_exits.clearRetainingCapacity();
    // SpikeParagonDamageZone.Process (10c3f40) follows the tower's
    // track suppliers, including their first shuffle after an upgrade.
    for (self.data.forests, self.forests) |*s, *forest| {
        if (s.areas.len != 1) continue;
        const members = if (bound) |m| &m.tower(self.data.weapons[s.slot].owner).?.forest.?.members else null;
        try @import("../towers/forest.zig").process(forest, self, s, true, members);
    }
    // SpiritTowerMovement.Process (10c8ba0) is registered after
    // existing towers and uses the new collision survivors.
    if (self.corvus) |*manager| try @import("../towers/heroes/corvus.zig").advance(manager, self);
    if (farm < self.economy.production.len) try economy.produceBefore(self, &farm, null);
    self.targets.range.enabled = false;
    if (self.data.streams) |s| try @import("../combat/streams.zig").advance(s, self);
    if (self.check_psi) @import("../towers/heroes/psi.zig").cap(self);
    return pending;
}

fn leak(self: *World, i: usize) !void {
    const b = &self.bloons.items[i];
    if (b.encounter != model.none and boss_runtime.leaked(self, b)) return;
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
    if (self.recovery) |*q| @import("../bloons/leak.zig").lost(q, self, lives_before - self.lives);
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
        if (shot.straight) continue;
        flight.beforeCompact(&shot.motion.emission_target, world);
        if (shot.target == 0 or shot.motion.landed) continue;
        if (world.attack(shot.attack).get(.arrival)) |arc| flight.updateTarget(arc, world, shot, false);
    }
    for (world.cycles) |*cycle| flight.beforeCompact(&cycle.pending_target, world);
    const index = &world.process_list.bloons;
    const unique = index.count == world.bloons.items.len;
    if (unique) for (world.bloons.items[first..]) |*b| {
        if (b.hp == 0 and b.tombstone_frames == 0) index.remove(b.id);
    };
    if (world.forests.len != 0) try @import("../towers/forest.zig").retire(world);
    world.targets.charges.compact(world);
    const remap = try world.factory.compact(world.alloc, &world.bloons, first);
    if (unique) {
        for (world.bloons.items[first..], first..) |*b, i| index.move(b.id, i);
    } else try world.process_list.indexBloons(world.bloons.items);
    return remap;
}

pub fn flushBloons(world: *World, round_end: bool) !void {
    if (!round_end and world.tick / 60 == world.factory.epoch) return;
    world.boss.destroyed.clearRetainingCapacity();
    try world.process_list.flush(world);
    if (!round_end and world.brackets.items.len != 0)
        try world.targets.beforeFlush(world.alloc, world.factory.order(world.brackets.items.len));
    for (world.cycles) |*cycle| flight.beforeFlush(&cycle.pending_target, world);
    for (world.shots.items) |*shot| flight.beforeFlush(&shot.motion.emission_target, world);
    // Spawner.CheckForRoundEnd (12b1a70) requests a full factory flush.
    // Factory.Flush (1eaaa50) retains only objects created since the
    // previous flush, instead of keeping 90% of the inactive suffix.
    const created = world.factory.slots.items.len + world.bloons.items.len - world.factory.live -| world.factory.previous_live;
    const reuse = if (round_end)
        try world.factory.flush(world.alloc, world.bloons.items.len, true)
    else
        try world.factory.begin(world.alloc, world.tick, world.bloons.items.len);
    if (round_end) world.factory.pool_size = @intCast(@min(world.factory.pool_size, world.bloons.items.len + created));
    for (world.process_list.forest_exits.items) |*exit| {
        exit.slot = if (exit.slot < reuse.len and !round_end) reuse[exit.slot] else model.none;
    }
    world.targets.charges.recycle(reuse, world.factory.pool_size);
    world.collisions.recycle(reuse);
    for (world.cycles) |*cycle| cycle.pending_target.recycle(reuse, world.factory.pool_size);
    for (world.shots.items) |*shot| shot.motion.emission_target.recycle(reuse, world.factory.pool_size);
}

fn moveBloon(self: *World, i: usize) !void {
    const b = &self.bloons.items[i];
    if (b.hp == 0) return;
    // Mutable.ProcessMute (1276ef0) expires Psi on the bloon's turn.
    // Resonance therefore queues behind splash shots from this tick.
    if (b.psi) |held| {
        if (held.end <= self.clock) try @import("../towers/heroes/psi.zig").finish(held, self, i);
        return;
    }
    if (b.knock) |q| {
        // KnockOutOfBounds.Process (12fc290) tests the current
        // position before moving, so damage follows the exit tick.
        if (@abs(b.pos.x) > 150 or @abs(b.pos.y) > 116) {
            b.knock = null;
            try @import("../combat/damage.zig").degrade(self, null, i, q.attack, q.slot, 1_000_000_000, &.{});
        } else b.pos = b.pos.add(q.step);
        return;
    }
    if (b.effects.len != 0) {
        const elapsed = b.elapsed + 1;
        try status.update(self, i, elapsed, .before_move);
        // ProcessMute (1276ef0) removes an expiring DoT before Bloon.Process
        // (12f42b0). OnDestroy (1324270) checks the deadline synchronously.
        try status.update(self, i, elapsed, .dot_expiry);
        if (self.bloons.items[i].hp == 0) return;
    }
    if (!try bloon.move(&self.bloons.items[i], self)) try leak(self, i);
    // MoabBarrageBloonBehavior.Process (1358870) checks the explosion
    // after Bloon.Process, so splits use the blimp's completed step.
    if (self.bloons.items[i].barrage) |*barrage| try @import("../towers/abilities/barrage.zig").update(barrage, self, i);
    if (self.bloons.items[i].encounter != model.none) try boss_runtime.afterMove(self, &self.bloons.items[i]);
    if (self.events != null) self.record(.movement, null, i, i, null, null);
}

fn process(self: *World, comptime between_rounds: bool) !void {
    const list = &self.process_list;
    try list.syncShots(self.shots.items);
    var next_sentry: usize = 0;
    const sentry_end = self.sentries.items.len;
    var cursor: usize = 0;
    while (cursor < list.active.items.len) : (cursor += 1) {
        const entry = &list.active.items[cursor];
        if (between_rounds and entry.* != .shot) continue;
        switch (entry.*) {
            .bloon => |id| try moveBloon(self, list.bloons.get(id) orelse continue),
            .shot => |id| {
                const i = list.shots.get(id) orelse continue;
                const shot = &self.shots.items[i];
                if (!shot.travel_due) continue;
                // An older damage callback can replace the endpoint.
                // CreateGreatWhiteEffect.Process (fc7870) expires the bite on
                // its first registered turn, independent of its Age model.
                if (!shot.straight and self.attack(shot.attack).has(.shark)) {
                    shot.ttl = 0;
                    continue;
                }
                if (shot.straight) {
                    if (self.events == null and !list.shots.duplicates and
                        self.shots.items.len - i >= 8 and list.active.items.len - cursor >= 8 and
                        projectile.travelGroup(self.shots.items[i..][0..8], list.active.items[cursor..][0..8]))
                    {
                        cursor += 7;
                        continue;
                    }
                    projectile.travelStraight(shot);
                } else try projectile.travel(shot, self);
                if (self.events != null) self.record(.travel, shot, i, null, null, null);
                if (between_rounds or shot.straight or shot.pierce <= 0 or shot.ttl == 0) continue;
                const attack = self.attack(shot.attack);
                const seek = attack.get(.seek) orelse continue;
                if (flight.deferred(seek) and attack.value(.trojan) == 0) flight.process(seek, self, shot, self.brackets.items);
            },
            .sentry => |id| {
                const i = ProcessList.sentryIndex(self.sentries.items[0..sentry_end], &next_sentry, id) orelse continue;
                try @import("../towers/sentry.zig").advance(&self.sentries.items[i], self);
            },
            .child_weapon => |i| {
                if (i == model.none or self.cycles[i].child != .ready) continue;
                const slot = self.data.weapons[i];
                const plane = slot.air != model.none and slot.controller and self.data.aircraft[slot.air].plane != null and self.cycles[i].companion.born != null;
                defer if (plane) air.advance(&self.aircraft[slot.air], self, slot);
                if (slot.air != model.none) {
                    const wing = &self.aircraft[slot.air];
                    if (!plane and slot.controller and self.cycles[i].plane == null) air.advance(wing, self, slot);
                    if (wing.parked) continue;
                }
                try weapon.advance(&self.cycles[i], self, i, null);
            },
            .fighter_movement => |i| {
                if (i == model.none) continue;
                const slot = self.data.weapons[i];
                air.fighter(&self.aircraft[slot.air], self, slot);
            },
            .suction => |id| {
                const i = list.bloons.get(id) orelse continue;
                const b = &self.bloons.items[i];
                if (b.held_by == model.none or b.wind_step != 0 or b.hp == 0) {
                    // Wind joins after release and takes its first step next tick.
                    b.held_by = model.none;
                    entry.suction = model.none;
                } else @import("../towers/scrapper.zig").move(&self.scrappers[b.held_by], self, b);
            },
            .trance => |id| {
                if (id == model.none) continue;
                if (list.bloons.get(id)) |i| {
                    if (@import("../towers/heroes/trance.zig").advance(self, &self.bloons.items[i])) continue;
                }
                entry.trance = model.none;
            },
            .glide => |id| {
                if (id == model.none) continue;
                if (list.bloons.get(id)) |i| {
                    if (@import("../boss/portal.zig").glide(self, &self.bloons.items[i])) continue;
                }
                entry.glide = model.none;
            },
            .wind => |id| {
                if (id == model.none) continue;
                if (list.bloons.get(id)) |i| {
                    if (@import("../combat/impact.zig").advanceWind(self, &self.bloons.items[i], list.winds.get(id).?)) continue;
                }
                if (self.forests.len != 0) @import("../towers/forest.zig").remove(self, id, model.none);
                _ = list.winds.remove(id);
                entry.wind = model.none;
            },
            .galvanized => |zone| {
                const i = list.bloons.get(zone.bloon) orelse continue;
                const b = &self.bloons.items[i];
                if (b.hp != 0 and b.sky.len != 0 and b.sky[0].charge.until == zone.until and zone.until > self.clock)
                    @import("../towers/sky.zig").steer(self, b, zone.created);
            },
            .timed_effect => |timer| {
                const i = list.bloons.get(timer.bloon) orelse continue;
                try status.runTimed(self, i, timer.order);
            },
        }
    }
    if (!between_rounds and sentry_end > 0) @import("../towers/sentry.zig").compact(self);
}

fn move(self: *World, pending: Scheduled) !void {
    const late_attacks = self.sentries.items.len != 0 or pending.child_weapons or
        for (self.cycles[self.data.firing..]) |*c| {
            if (c.plane != null) break true;
        } else false;
    // Seekers and late attacks use the old segment and the live transform.
    self.brackets.clearRetainingCapacity();
    const needs_segments = late_attacks or for (self.shots.items) |*shot| {
        if (shot.straight or shot.pierce <= 0) continue;
        const a = self.attack(shot.attack);
        // A collision can query this segment list before the
        // following tick's Path.Process rebuilds it.
        if (a.value(.sky).len != 0) break true;
        if (!a.instant) if (a.get(.bounce)) |bounce| {
            if (bounce.delay == 0) break true;
        };
        if (!shot.travel_due) continue;
        if (!a.has(.lightning) and shot.motion.bounce_due == null) {
            const seek = a.get(.seek) orelse continue;
            if (shot.elapsed + 1 < shot.motion.search_at or seek.delay != 0) continue;
        }
        break true;
    } else false;
    if (needs_segments) {
        try self.brackets.resize(self.alloc, self.bloons.items.len);
        for (self.brackets.items, self.bloons.items) |*q, *b| q.* = .{ .path = b.path, .distance = b.distance, .off_track = b.offTrack() };
        if (late_attacks) self.targets.segments = self.brackets.items;
    }

    if (self.process_list.outside_track.items.len != 0) try weapon.trackEntries(self);
    try process(self, false);
    if (self.dragging) @import("../towers/shark.zig").follow(self);
    self.targets.segments = &.{};
    self.targets.count = null;
    // LayersExhaused can emit a projectile even when the last
    // existing projectile has already moved. Publish it this tick.
    try finishTravel(self);
    if (self.lives > 0) {
        var damaged = pending.damaged.items;
        for (self.data.schedule[pending.cursor..self.cursor], pending.first..) |event, i| {
            self.bloons.items[i].hp = event.hp;
            if (damaged.len != 0 and damaged[0].index == i) {
                self.bloons.items[i].hp = damaged[0].hp;
                damaged = damaged[1..];
            }
            try publishSpawn(self, i);
        }
    }
    // A later leak can destroy earlier survivors in this same pass.
    const remap = try compactBloons(self);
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

fn damageOnSpawn(self: *World, index: usize) !void {
    for (self.shots.items) |*shot| {
        const a = self.attack(shot.attack);
        const health = a.get(.health) orelse continue;
        if (!health.spawn_only or shot.pierce == 0) continue;
        const enemy = &self.bloons.items[index];
        const layer = self.data.layers[enemy.layer];
        if (health.tags != 0 and health.tags & layer.tags == 0) continue;
        if (!@import("../combat/eval.zig").allows(a.collision, layer, enemy, self)) continue;
        try @import("../combat/damage.zig").strikeAt(self, shot, index, true);
        if (self.bloons.items[index].hp == 0) break;
    }
}

pub fn onSpawn(self: *World, index: usize) !void {
    try damageOnSpawn(self, index);
    try publishSpawn(self, index);
}

fn publishSpawn(self: *World, index: usize) !void {
    const b = &self.bloons.items[index];
    self.record(.spawn, null, index, index, null, null);
    if (self.data.encounters.len != 0) try boss_runtime.enter(self, b);
    for (self.benjamin) |entry| @import("../towers/heroes/benjamin.zig").spawn(entry, self, b);
    if (self.preemptive) try weapon.onSpawn(self, b);
    if (self.forests.len != 0 and self.bloons.items[index].hp != 0) try @import("../towers/forest.zig").spawn(self, index);
}

pub fn advance(self: *World) !void {
    try advanceBound(self, null);
}

pub fn advanceBound(self: *World, m: ?*const Match) !void {
    if (!self.active) return error.InactiveRound;
    if (self.tick == 0x7fffffff or self.frame == model.max_frames) return error.ClockLimit;
    self.tick += 1;
    self.frame += 1;
    self.economy.staging = true;
    self.fires.clearRetainingCapacity();
    try flushBloons(self, false);
    // Lock before any delegate can spawn a sibling or reserve a wave.
    self.process_list.lock();
    for (self.data.allies) |*ally| ally.advance();
    // Active simulation time advances even with no active abilities.
    // A Temple's launch delay and grants share this clock.
    self.clock += 1;
    if (self.boss.actors.items.len != 0) try boss_runtime.advance(self);
    if (self.primordial) |*s| if (!s.advance(self)) {
        self.primordial = null;
        self.rebind = true;
    };
    if (self.recovery) |*q| @import("../bloons/leak.zig").advance(q, self);
    if (self.timers.len != 0) ability.advanceTimers(self);
    if (self.economy.pickups.items.len != 0) economy.collect(&self.economy, self, .early);
    for (self.blades) |*entry| try @import("../towers/abilities/blades.zig").advance(entry, self);
    if (self.supplies.items.len != 0) try @import("../economy/resupply.zig").advance(self);
    for (self.squadrons) |*s| s.advance(self);
    if (!emptyWave(self)) {
        const pending = try combat(self, m);
        try move(self, pending);
    }
    try self.process_list.unlock();
    self.fire_count += self.fires.items.len;
    self.economy.settle(self);
    if (self.lives > 0) {
        if (self.overlap) |flow| {
            if (flow.scan(self)) self.rebind = true;
            return;
        }
        const calendar = @import("../boss/calendar.zig");
        calendar.update(self);
        if (self.cursor < self.data.schedule.len or !calendar.cleared(self)) return;
        if (self.dragging and @import("../towers/shark.zig").blocksRound(self)) return;
        for (self.shots.items) |p| if (p.motion.hook) |hook| {
            if (hook.returning) return;
        };
        if (m) |match| _ = calendar.expired(self, match.number);
    }
    self.active = false;
    try self.process_list.flush(self);
    if (self.lives > 0) {
        try ability.trigger(self, .end);
        economy.finish(&self.economy, self);
    }
}

// Empty gaps with no registered behavior can advance without a combat pass.
// Keep the ordinary tick/flush/timer and round-end paths, including the tick
// that crosses a factory epoch or actually reserves the next wave.
fn emptyWave(w: *const World) bool {
    return w.weapon_order.slots.len == 0 and w.economy.production.len == 0 and w.bloons.items.len == 0 and w.shots.items.len == 0 and
        w.cursor < w.data.schedule.len and w.data.schedule[w.cursor].frame > w.frame and
        w.created.items.len == 0 and w.process_list.active.items.len == 0 and w.process_list.pending.items.len == 0 and
        w.shot_factory.slots.items.len == 0 and w.shot_factory.epoch == w.tick / 60 and w.collisions.count == 0 and
        w.sentries.items.len == 0 and w.boss.actors.items.len == 0 and w.forests.len == 0 and
        w.idols.len == 0 and w.wards.items.len == 0 and w.hexes.items.len == 0 and w.rods.items.len == 0 and
        w.gust_until <= w.clock and w.charged_until <= w.clock and !w.dragging and w.spikes == null and
        w.carpet == null and w.strike == null and w.single_out == null and w.magus == null and w.corvus == null and
        w.hooks == null and w.map_actor == null and w.data.streams == null and !w.check_psi and w.brackets.items.len == 0;
}
