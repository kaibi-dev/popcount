//! Resolve the active weapon slots of a match. Rebinding translates durable
//! owner IDs to dense local indices, including owners of retired projectiles.
const std = @import("std");
const model = @import("../catalog/model.zig");
const rounds = @import("schedule.zig");
const Match = @import("match.zig").Match;
const Tower = @import("match.zig").Tower;
const World = @import("world.zig").World;
const track = @import("../core/track.zig");
const supply = @import("../towers/supply.zig");
const money = @import("../economy/economy.zig");
const Allocator = std.mem.Allocator;
const none = model.none;
const air = @import("../towers/air/air.zig");
const scrap = @import("../towers/scrapper.zig");
const comanche = @import("../towers/air/comanche.zig");
const temple = @import("../towers/temple.zig");
const subtower = @import("../towers/subtower.zig");
const Momentum = @import("../towers/timing.zig").Momentum;
const variants = @import("../towers/variants.zig");
const ability = @import("../towers/abilities/ability.zig");
const support = @import("../towers/support.zig");

fn providerFor(a: Allocator, map: anytype, t: *const Tower) !*@import("state/economy.zig").Economy.Provider {
    const entry = try map.getOrPut(a, t.id);
    if (!entry.found_existing) {
        entry.value_ptr.* = try a.create(@import("state/economy.zig").Economy.Provider);
        entry.value_ptr.*.* = .{ .owner = t.id, .earned = @floatCast(t.earned) };
    }
    return entry.value_ptr.*;
}

noinline fn farmSchedule(m: *const Match, a: Allocator, old: ?*const World, spec: *money.Input) !void {
    var accounts: std.ArrayList(money.Account) = .empty;
    var balances: std.ArrayList(money.Balance) = .empty;
    var collectors: std.ArrayList(money.Collector) = .empty;
    var banks: std.ArrayList(u32) = .empty;
    spec.loans = m.loans;
    spec.cursor = m.cursor;
    if (old) |w| spec.pickups = w.economy.pickups.items;
    var central: f32 = 1;
    for (m.towers.items) |*t| central = @max(central, m.profile(t).central);
    for (m.towers.items) |*t| {
        const p = m.profile(t);
        if (p.collector) try collectors.append(a, .{ .center = t.pos, .radius = if (p.collection.radius != 0) p.collection.radius else t.range, .owner = t.id, .rules = p.collection });
        if (p.farmer) |f| if (f.camo) |c| {
            try collectors.append(a, .{ .center = t.pos, .radius = if (c.rules.radius != 0) c.rules.radius else t.range, .owner = t.id, .rules = c.rules, .camo_only = true });
        };
        // CashPerTowerInMakeshiftArea.OnRoundComplete (1031130) counts
        // each receiver at its current height across the host's areas.
        var cash = t.trade.cash;
        if (p.cash_per_occupant != 0) for (m.towers.items) |*occupant| {
            if (occupant.terrain.host == t.id and !occupant.passenger) cash += p.cash_per_occupant;
        };
        if (!(p.collector and p.collection.count) and p.farm == null and !p.trap and cash == 0 and p.round_lives == 0) {
            for (p.abilities) |power| {
                for (power.effects) |e| {
                    if (e == .drops) break;
                } else continue;
                break;
            } else continue;
        }
        var state = money.Balance{ .next = 0, .ready = 0, .cash = t.bank, .interest_from = t.interest, .deposited = t.deposited };
        if (p.farmer) |f| if (f.peels != 0) if (old) |w| {
            for (w.data.economy.accounts, w.economy.balances) |prior, b| {
                if (prior.owner == t.id) state.peels = b.peels;
            }
        };
        if (p.farm) |id| {
            var farm = spec.farms[id];
            if (t.crates) |c| c.apply(&farm);
            var reuse = false;
            if (old) |w| {
                for (w.data.economy.accounts, w.economy.balances) |prior, b| {
                    if (prior.owner != t.id) continue;
                    state.ready = b.ready;
                    if (!m.ready_for_round) state.camo_count = b.camo_count;
                    state.regrows = b.regrows;
                    if (!m.ready_for_round and prior.farm != null and
                        (if (prior.crates) |c| c.count else w.data.economy.farms[prior.farm.?].count) == farm.count)
                    {
                        reuse = true;
                        state.next = b.next;
                    }
                    break;
                }
            }
            if (!reuse and m.active) {
                while (state.next < farm.count and farm.due(spec.first, spec.duration, state.next) <= m.tick) state.next += 1;
            }
            if (farm.bank != null) try banks.append(a, @intCast(accounts.items.len));
        }
        try accounts.append(a, .{ .owner = t.id, .pos = t.pos, .z = t.terrain.height, .farm = p.farm, .income = t.income * m.powers.income(t.id), .central = if (t.tiers[0] == 4) central else 1, .round_cash = cash, .round_lives = p.round_lives, .regen = if (p.regeneration) |r| r.amount else 0, .regen_cap = if (p.regeneration) |r| @as(f32, @floatCast(m.data().setup.lives)) + r.extra else 0, .crates = t.crates });
        if (p.farm != null and m.data().powers.len != 0) @import("../economy/farmer.zig").configure(m, t, &accounts.items[accounts.items.len - 1]);
        try balances.append(a, state);
    }
    spec.banks = banks.items;
    spec.accounts = accounts.items;
    spec.balances = balances.items;
    spec.collectors = collectors.items;
}

// BeastHandlerLeash.Process (1026d20) maintains a child per path. The
// profile can reorder the weapons on upgrade, but the path stays the same.
// Keep combat credit on the handler and expose the child for observation.
pub const Leashed = struct {
    pub const base = 0x300000000;
    pub const names = [_][]const u8{ "Piranha", "Microraptor", "Gyrfalcon" };

    key: i64,
    path: u32,
    name: []const u8,
    pet: *const @import("../towers/handler.zig").Pet,
    weapon: *const model.Weapon,

    pub fn get(m: *const Match, weapon: *const model.Weapon) ?Leashed {
        const t = m.tower(weapon.owner) orelse return null;
        const h = t.handler orelse return null;
        const pets = m.profile(t).handler.?.pets;
        if (weapon.slot >= pets.len or weapon.generation != t.generation) return null;
        const path = pets[weapon.slot].path;
        const pet = if (h.pets[path]) |*p| p else return null;
        if (pet.parent != null) return null;
        return .{
            .key = base + t.id * 3 + path,
            .path = path,
            .name = names[path],
            .pet = pet,
            .weapon = weapon,
        };
    }

    pub fn find(m: *const Match, key: i64) ?Leashed {
        const w = if (m.world) |*world| world else return null;
        for (w.data.weapons[0..w.data.firing]) |*weapon| {
            const child = get(m, weapon) orelse continue;
            if (child.key == key) return child;
        }
        return null;
    }
};

const Slots = struct {
    alloc: Allocator,
    m: *Match,
    source: ?*const World,
    map: []u32,
    list: std.ArrayList(model.Weapon) = .empty,
    prior: std.ArrayList(u32) = .empty,
    reordered: std.ArrayList(struct { first: u32, slots: []const u32 }) = .empty,
    groups: std.ArrayList(comanche.Group) = .empty,
    wings: std.ArrayList(air.Setup) = .empty,
    machines: std.ArrayList(scrap.Setup) = .empty,
    momentum: std.ArrayList(Momentum) = .empty,
    controls: std.ArrayList(supply.Pointer) = .empty,
    providers: std.ArrayList(model.Provider) = .empty,
    arctic_zones: u64 = 0,
    zones: std.ArrayList(model.Zone) = .empty,
    allies: std.ArrayList(@import("../towers/mixture.zig").Ally) = .empty,
    forests: std.ArrayList(@import("../towers/forest.zig").Setup) = .empty,
    graves: u32 = 0,
    income: f32,

    fn previous(s: *const Slots, t: *const Tower, index: u32, exact: bool) ?u32 {
        const w = s.source orelse return null;
        for (w.data.weapons[0..w.data.firing], 0..) |old, i| {
            if (old.owner == t.id and old.slot == index and (!exact or t.generation == old.generation)) return @intCast(i);
        }
        return null;
    }

    // DartlingMaintainLastPos.OnUpgraded (1046dc0) restores the matching
    // RotateToPointer angle, falling back to barrel zero for added barrels.
    fn pointer(s: *Slots, t: *const Tower, key: u32) !u32 {
        var aim = t.pointer;
        if (s.source) |w| {
            const previous_slot = s.previous(t, key, false) orelse s.previous(t, 0, false);
            if (previous_slot) |slot| {
                const old = w.data.weapons[slot];
                if (old.control != none) {
                    const prior = w.controls[old.control];
                    aim.angle = prior.angle;
                    aim.velocity = if (old.generation == t.generation) prior.velocity else 0;
                }
            }
        }
        const control: u32 = @intCast(s.controls.items.len);
        try s.controls.append(s.alloc, aim);
        return control;
    }

    fn wing(s: *Slots, t: *const Tower, cfg: air.Config, mode: model.Target, delay: u32, old: ?u32) !u32 {
        const points = if (delay == 0) try s.alloc.dupe(track.Vec, t.waypoints[0..t.point_count]) else &.{};
        var setup = try cfg.setup(mode, t.pos, t.range, points, delay);
        // AirUnit.Attatched (100c7d0) copies the parent transform. An
        // existing plane keeps its live transform across a rebind below.
        if (setup.plane != null) setup.initial.height = if (t.temple.count != 0) 250 else t.terrain.height;
        if (setup.plane != null and t.temple.count != 0) setup.initial.angle = 0;
        var previous_order: u64 = 0;
        if (old) |index| {
            const prior = s.source.?;
            const ref = prior.data.weapons[index];
            if (ref.air != none) {
                const prev = prior.data.aircraft[ref.air];
                if (prev.wing) |flight| previous_order = flight.order;
                setup.initial = prior.aircraft[ref.air];
                const state = &setup.initial;
                // PathMovement.UpdatedModel (10a6a90) clears the supplier.
                // FindCurrSupplier (10a4fd0) keeps phase but leaves the path
                // until catch-up succeeds. Ordinary rebinds keep following.
                if (setup.plane != null and t.temple.count == 0 and ref.generation != t.generation and !state.taking_off)
                    state.following = false;
                if (delay == 0 and (prev.mode != mode or ref.guidance != t.guidance)) {
                    state.waypoint = 0;
                    if (prev.mode != mode) {
                        state.destination = if (mode == .Pursuit) state.pos else null;
                        if (!state.taking_off) state.following = false;
                    }
                    if (mode == .Centered and points.len != 0) state.following = false;
                }
                if (setup.hover) |h| if (h.cooldown < 0) {
                    state.hover.cooldown = 0;
                };
                if (!setup.valid()) return error.InvalidAircraft;
            }
        }
        if (setup.wing) |*flight| {
            flight.order = t.wing_order;
            flight.config.speed *= s.m.powers.dart_rate;
            if (previous_order != flight.order) {
                setup.initial.wing = @import("../towers/air/wingmonkey.zig").init(s.source, flight.config, t.camo);
                setup.initial.destination = setup.initial.pos;
            }
        }
        @import("../towers/air/jet.zig").scale(&setup, t.workshop.movement);
        if (setup.heli != null or setup.fighter != null or setup.plane != null) setup.speed *= s.m.powers.dart_rate;
        if (setup.jet) |*j| {
            j.pursuit = t.pursuit;
            j.alternate = t.focus;
            if (@import("../towers/grants.zig").find(s.m, t.id, .flight)) |g| {
                const scale = g.effect.flight.speed;
                j.boost = true;
                @import("../towers/air/jet.zig").scale(&setup, scale);
            }
            if (!t.pursuit and t.point_count == 1 and (old == null or s.source.?.data.weapons[old.?].guidance != t.guidance)) {
                setup.initial.jump = .{ .point = t.waypoints[0], .lift = j.config.up };
            }
        }
        const id: u32 = @intCast(s.wings.items.len);
        try s.wings.append(s.alloc, setup);
        return id;
    }

    fn child(s: *Slots, t: *const Tower, unit: *const subtower.Spec, key: u32, pos: track.Vec, height: f32, retreat: ?track.Vec) !u32 {
        return s.spawnChild(t, unit, key, pos, height, retreat, null);
    }

    fn spawnChild(s: *Slots, t: *const Tower, unit: *const subtower.Spec, key: u32, pos: track.Vec, height: f32, retreat: ?track.Vec, item: ?*const @import("../towers/heroes/geraldo.zig").Deployment) !u32 {
        const cfg = unit.aircraft;
        const sync = if (item) |u| u.kind == .PetRabbit or u.kind == .ShootyTurret else s.m.profile(t).sync_priority and (cfg != null or unit.orbit != null);
        const mode = if (sync) t.mode orelse unit.mode else unit.mode;
        var wing_id: u32 = none;
        if (cfg) |motion| {
            var old = s.previous(t, key, false);
            // UCAV.Activate / Deactivate (11a1af0, 11a21c0) transfer
            // PathMovement.Copy (10a4de0) but create a new weapon.
            if (old == null and motion.patterns.len != 0 and s.m.profile(t).drones != null) {
                if (s.source) |src| for (src.data.weapons[0..src.data.firing], 0..) |prev, j| {
                    if (prev.owner == t.id and prev.air != none and src.data.aircraft[prev.air].plane != null) {
                        old = @intCast(j);
                        break;
                    }
                };
            }
            var anchor = t.*;
            if (item != null) {
                anchor.pos = pos;
                anchor.point_count = 0;
            }
            wing_id = try s.wing(&anchor, motion, mode, 0, old);
            const setup = &s.wings.items[wing_id];
            // Aircraft summoned later receive Range:Etienne and
            // Range:Etienne2. PathMovement.Copy retains that scale
            // when the UCAV reverts to its permanent form.
            if (key >= @import("../towers/air/drones.zig").Swarm.base and s.m.profile(t).drones != null) {
                var bonus: f32 = 0;
                for (s.m.profile(t).support.buffs) |buff| if (buff.kind == .range) {
                    bonus += buff.value;
                };
                setup.initial.drone.range_scale = 1 + bonus;
            }
            if (motion.heli != null) {
                setup.reinforcement = true;
                setup.retreat = retreat;
                if (old == null) {
                    setup.initial.pos = pos;
                    setup.initial.angle = pos.scaled(-1).rotation();
                }
            }
            // AbilityCreateTower.Activate (1121710) creates a separate
            // flyer at the summoner. PermaPhoenix keeps its own circle.
        }
        var effects = if (item == null) try support.weaponEffects(s.m, t, unit.orbit != null) else @import("../towers/variants.zig").Effects{};
        if (item) |u| {
            try u.buffs.apply(&s.m.data().geraldo.?, &effects);
            if (u.kind == .BottleHotSauce) {
                try t.items.apply(&s.m.data().geraldo.?, &effects);
                if (t.camo) try effects.add(.visibility, 1);
            }
        }
        if (t.ascended != null) if (s.m.profile(t).ascension) |q| {
            try effects.add(.damage, q.orb_damage);
            try effects.add(.pierce, q.orb_pierce);
        };
        for (unit.weapons, 0..) |part, i| {
            const slot = key + @as(u32, @intCast(i));
            const prior = s.previous(t, slot, false) orelse none;
            if (prior != none) s.map[prior] = @intCast(s.list.items.len);
            try s.prior.append(s.alloc, prior);
            const attack = try s.m.bank.derive(s.m.storage.allocator(), s.m.data().setup.attacks, part.attack, .{}, effects.slice());
            const base = s.m.data().setup.attacks[part.attack];
            const sites: []const @import("../bloons/bloon.zig").Point = if (base.has(.deployment)) blk: {
                for (s.m.abilities.children.items) |c| {
                    if (c.key != key) continue;
                    for (c.patterns) |pattern| if (pattern.slot == i) break :blk try pattern.targets(s.m, s.alloc);
                }
                break :blk &.{};
            } else &.{};
            try s.list.append(s.alloc, .{
                .sites = sites,
                .control = if (base.value(.turn) > 0 or base.has(.supply)) try s.pointer(t, slot) else none,
                .slot = slot,
                .generation = t.generation,
                .guidance = t.guidance,
                .owner = t.id,
                .attack = attack,
                .gate = part.gate,
                .controller = if (item != null and item.?.kind == .GenieBottle) i + 1 == unit.weapons.len else i == 0,
                .mode = part.priority orelse mode,
                .pos = pos,
                .air = wing_id,
                .orbit = unit.orbit,
                .not_before = if (t.paragon) |paragon| paragon.ready +| @as(u32, if (unit.orbit != null) 1 else 0) else 0,
                .muted_until = s.m.abilities.shutoff(t.id),
                // AbilityCreateTower.Activate (1121710) places the
                // air-based orbit at Z 250 independently of terrain.
                .height = if (unit.orbit != null) 250 else if (item != null and item.?.kind == .ShootyTurret) height else height + unit.height,
                .income = s.income,
                .ready = if (part.starting > 0) s.m.tick +| part.starting else 0,
            });
        }
        return wing_id;
    }

    fn drones(s: *Slots, t: *const Tower, fleet: *const @import("../towers/air/drones.zig").Fleet, swarm: ?@import("../towers/air/drones.zig").Swarm) !void {
        const base: u32 = if (swarm == null) 0 else @import("../towers/air/drones.zig").Swarm.base;
        for (0..fleet.count) |i| {
            if (swarm) |q| if (q.gone(i)) continue;
            const key = base + @as(u32, @intCast(i)) * 64;
            const first = s.list.items.len;
            const selected = fleet.mode(t.mode orelse .First, i);
            const id = try s.child(t, &fleet.unit, key, t.pos, t.terrain.height, null);
            for (s.list.items[first..]) |*item| item.mode = selected;
            const setup = &s.wings.items[id];
            setup.drone = .{ .owner = t.id, .returning = if (swarm) |q| q.returning else false, .clearance = fleet.clearance, .range = t.range, .radius = s.m.data().shop[t.shop].shape.radius, .idle = fleet.idle };
            setup.reinforcement = false;
            setup.initial.drone.ordinal = @intCast(i + if (swarm != null) @as(usize, 16) else 0);
            if (s.previous(t, key, false) == null) {
                const state = &setup.initial;
                state.delay = fleet.delay;
                state.drone.ignore = fleet.ignore;
                state.pos = t.pos.add(fleet.start[i]);
                if (fleet.end.len > i) state.destination = t.pos.add(fleet.end[i]);
            }
        }
    }

    noinline fn squadron(s: *Slots, t: *const Tower) !void {
        const p = s.m.profile(t);
        if (p.drones) |*fleet| {
            try s.drones(t, fleet, null);
            for (s.m.abilities.slots.items) |slot| {
                if (slot.owner == t.id and slot.swarm != null) try s.drones(t, slot.swarm.?.fleet, slot.swarm);
            }
        }
        for (s.m.geraldo.units.items) |*u| {
            const unit = if (u.version.unit) |*v| v else continue;
            const attached = u.kind == .BottleHotSauce;
            const parent = if (attached) s.m.geraldo.find(u.owner) else null;
            if ((if (parent) |g| g.owner else u.owner) != t.id) continue;
            const pos = if (attached and parent == null) t.pos else u.pos;
            const height = if (attached) 250 else u.height;
            _ = try s.spawnChild(t, unit, u.key, pos, height, null, u);
        }
        var hidden = false;
        for (s.m.abilities.children.items) |c| {
            if (c.owner != t.id or c.pending) continue;
            _ = try s.child(t, c.spec, c.key, c.site.pos, c.site.height, null);
            if (c.spec.aircraft != null and c.phoenix == null) hidden = true;
        }
        if (!hidden) if (p.permanent) |*unit| {
            _ = try s.child(t, unit, subtower.Phoenix.slot, t.pos, t.terrain.height, null);
            if (p.drones != null) _ = try @import("../towers/air/drones.zig").launcher(s.m);
        };
        if (p.reinforcements) |*q| {
            var group = comanche.Group{ .owner = t.id, .camo = t.camo, .state = t.defence, .config = q };
            for (t.defence.starts, 0..) |start, j| {
                const pos = start orelse continue;
                const key = comanche.base + @as(u32, @intCast(j)) * 64;
                group.indices[j] = try s.child(t, &q.unit, key, pos, 0, if (t.defence.retreating) pos else null);
            }
            if (!q.immediate) try s.groups.append(s.alloc, group);
        }
        var effects: variants.Effects = .{};
        if (t.paragon != null) {
            effects = try support.effectsFor(s.m, t);
        } else {
            try t.temple.transform(false, &effects);
            if (t.temple.count != 0) {
                const scale = try temple.childEffects(s.m, t, &effects);
                if (scale != 0) try effects.add(.range, scale);
            }
            if (t.trade.rate != 1) try effects.add(.rate, t.trade.rate);
        }
        const spectre = t.temple.count != 0;
        var base: u32 = temple.fleet_base;
        for (s.m.profile(t).fleet, 0..) |unit, group| {
            if (spectre) base = temple.fleet_base * @as(u32, @intCast(group + 1));
            for (0..unit.count) |j| {
                const old = s.previous(t, base, unit.reset);
                const id = try s.wing(t, unit.aircraft, unit.mode, if (spectre) 0 else 1 + @as(u32, @intCast(j)) * unit.interval, old);
                for (unit.weapons, 0..) |part, i| {
                    const slot = base + @as(u32, @intCast(i));
                    const prior = s.previous(t, slot, unit.reset) orelse none;
                    if (prior != none) s.map[prior] = @intCast(s.list.items.len);
                    try s.prior.append(s.alloc, prior);
                    const id_attack = try s.m.bank.derive(s.m.storage.allocator(), s.m.data().setup.attacks, part.attack, .{ .spectre = spectre }, effects.slice());
                    // CheckTempleCanFire (f93d40) suppresses the attack,
                    // leaving an existing AirUnit free to keep moving.
                    const muted = if (spectre) t.temple.until +| @as(u32, @intFromBool(old == null or t.temple.pending)) else 0;
                    try s.list.append(s.alloc, .{ .slot = slot, .generation = t.generation, .owner = t.id, .attack = id_attack, .muted_until = muted, .not_before = if (t.paragon) |par| par.ready else 0, .gate = part.gate, .controller = i == 0, .mode = part.priority orelse if (p.sync_priority) t.mode orelse unit.mode else unit.mode, .pos = t.pos, .air = id, .height = t.terrain.height, .income = s.income, .ready = 0 });
                }
                base += 64;
            }
        }
    }

    noinline fn early(s: *Slots, data: *model.Inputs) !void {
        var sequences: std.ArrayList(ability.Sequence) = .empty;
        for (s.m.abilities.slots.items) |*slot| {
            const r = slot.run orelse continue;
            const t = s.m.tower(slot.owner) orelse return error.MissingAbilityOwner;
            const q = r.attack;
            const resume_at = if (t.lifted) none else s.m.abilities.paused(t.id, true);
            var seq: u32 = none;
            if (q.phases.len != 0) {
                seq = @intCast(sequences.items.len);
                var state = ability.Sequence{ .owner = t.id, .start = r.start, .phase = 0, .count = @intCast(q.phases.len), .seen = &.{} };
                if (s.previous(t, r.key, false)) |index| {
                    const w = s.source.?;
                    state = w.sequences[w.data.weapons[index].activation.?.sequence];
                    state.seen = try s.alloc.dupe(u32, state.seen);
                }
                try sequences.append(s.alloc, state);
            }
            var effects: variants.Effects = if (t.paragon != null) try support.effectsFor(s.m, t) else .{};
            if (t.paragon == null) try support.paragonSupport(t, s.m.profile(t).hero != null, true, &effects);
            // IncreaseRangeModel.RangeMutator (15eaf00) visits every
            // descendant attack, including ActivateAttack's replacement.
            if (t.paragon == null) if (@import("../towers/grants.zig").find(s.m, t.id, .increaseRange)) |grant| {
                const e = grant.effect;
                try effects.add(.rangeScale, e.increaseRange.factor);
                try effects.add(.rangeAdd, e.increaseRange.add);
            };
            // DamageUpPerAbilityActivate (f976f0 / f97810) stores the
            // number of activations before each spawned projectile.
            if (s.m.profile(t).beacon) |b| {
                const n: f32 = @floatFromInt(@min(t.beacon_uses, b.max));
                try effects.add(.damageMultiplier, 1 + b.per_cast * n);
            }
            if (s.m.powers.links > 0) try @import("../powers/techbot.zig").abilityDamage(s.m, t, &effects);
            if (slot.spec.pet) |path| {
                const cfg = &s.m.profile(t).handler.?;
                try @import("../towers/handler.zig").scale(cfg, cfg.spec(path).?, &t.handler.?.pets[path].?, &effects);
            }
            for (q.group, 0..) |part, i| {
                const original = effects.count;
                defer effects.count = original;
                if (q.once and s.m.team.unique > 0 and t.paragon == null) {
                    // RateMultiplierPerTower (1265050) acts on the one-shot
                    // weapon's sentinel rate. PCAT 117 can carry that sentinel
                    // with Veteran Monkey Training already subtracted.
                    const sentinel: f32 = 99_999;
                    const rate = data.attacks[part.attack].rate;
                    if (rate == sentinel - sentinel * 0.03) try effects.add(.rateDivisor, rate / sentinel);
                    const bonus = @as(f32, @floatFromInt(s.m.team.unique)) * s.m.data().knowledge.?.unique_bonus;
                    try effects.add(.rateDivisor, 1 + bonus);
                }
                const key = r.key + @as(u32, @intCast(i));
                const prior = s.previous(t, key, false) orelse none;
                if (prior != none) s.map[prior] = @intCast(s.list.items.len);
                try s.prior.append(s.alloc, prior);
                const trigger = ability.Trigger{ .start = r.start, .end = r.end, .automatic = part.auto, .main_rotation = part.mainRotation, .spin = part.spin, .sequence = seq, .phase = @intCast(i), .limit = if (seq != none) q.phases[i] else 0 };
                try s.list.append(s.alloc, .{
                    .slot = key,
                    .generation = t.generation,
                    .owner = t.id,
                    .attack = try s.m.bank.derive(s.m.storage.allocator(), data.attacks, part.attack, .{ .scrap = r.scrap }, effects.slice()),
                    .pos = t.pos,
                    .height = t.terrain.height,
                    .mode = if (q.replace or data.attacks[part.attack].has(.scrap)) t.mode orelse part.mode else part.mode,
                    .income = s.income,
                    .ready = r.created +| part.starting,
                    .muted_until = resume_at,
                    .marks = s.m.profile(t).marks,
                    .activation = trigger,
                    .timing = .{ .next_critical = slot.next_critical },
                    .control = if (data.attacks[part.attack].get(.supply)) |q_supply| if (q_supply.select) try s.pointer(t, key) else none else none,
                });
            }
        }
        data.early = @intCast(s.list.items.len);
        data.sequences = sequences.items;
    }

    fn transformed(s: *Slots, t: *const Tower, q: *const @import("../powers/powers.zig").Morph) !void {
        const effects = try support.effectsFor(s.m, t);
        var mode = t.mode orelse q.targets[0];
        if (std.mem.findScalar(model.Target, q.targets, mode) == null) mode = q.targets[0];
        for (q.weapons, 0..) |part, i| {
            const key = 0x40000000 + @as(u32, @intCast(i));
            const prior = s.previous(t, key, false) orelse none;
            if (prior != none) s.map[prior] = @intCast(s.list.items.len);
            try s.prior.append(s.alloc, prior);
            const id = try s.m.bank.derive(s.m.storage.allocator(), s.m.data().setup.attacks, part.attack, .{}, effects.slice());
            try s.list.append(s.alloc, .{ .owner = t.id, .slot = key, .generation = t.generation, .attack = id, .gate = part.gate, .pos = t.pos, .height = t.terrain.height, .mode = part.priority orelse mode, .income = s.income, .ready = s.m.tick +| part.starting, .muted_until = s.m.abilities.paused(t.id, false) });
        }
    }

    // Weapon.UpdatedModel (f43470) recalculates rate without clearing
    // lastEmission. Preserve only clocks of identifiable
    // secondary attacks. New slots and unrelated replacements start fresh.
    fn continuation(s: *const Slots, t: *const Tower, key: u32, attack: *const model.Attack) ?*const @import("../towers/weapon.zig").Cycle {
        if (key == 0 or (t.temple.count == 0 and !attack.has(.mixture) and !attack.has(.supply))) return null;
        if (t.temple.count != 0) {
            const prior_world = s.source orelse return null;
            for (prior_world.data.weapons[0..prior_world.data.firing], 0..) |prev, j| {
                if (prev.owner == t.id and std.mem.eql(u8, prior_world.attack(prev.attack).attack_name, attack.attack_name)) return &prior_world.cycles[j];
            }
            return null;
        }
        const previous_slot = s.previous(t, key, false) orelse return null;
        const old = s.source.?;
        const before = old.attack(old.data.weapons[previous_slot].attack);
        if (attack.get(.mixture)) |recipe| {
            if (!before.has(.mixture) or recipe.acid != before.get(.mixture).?.acid) return null;
        } else if (!before.has(.supply) or !std.meta.eql(attack.get(.supply).?, before.get(.supply).?)) return null;
        return &old.cycles[previous_slot];
    }

    noinline fn add(s: *Slots, t: *const Tower) !void {
        if (t.morph) |q| return s.transformed(t, q);
        const p = s.m.profile(t);
        const a = s.alloc;
        const input = &s.m.data().setup;
        var effects = try support.effectsFor(s.m, t);
        var recipient: u32 = none;
        if (s.m.recipes.active() or t.terrain.coating.ammo != 0) {
            recipient = @intCast(s.allies.items.len);
            var ally = @import("../towers/mixture.zig").from(s.m, t);
            if (s.source) |old| {
                for (old.data.allies) |q| if (q.owner == t.id) {
                    ally.state = q.state;
                    break;
                };
            }
            ally.pool = t.terrain.coating;
            if (ally.pool.ammo == 0) {
                ally.state.pool = 0;
                ally.state.next_refill = 0;
            } else if (s.m.ready_for_round) {
                ally.refill();
            } else if (ally.state.next_refill == 0) {
                ally.state.next_refill = ally.pool.refresh;
            }
            try s.allies.append(a, ally);
        }
        try s.providers.append(a, .{ .base = @as(u64, 1) << @intCast(t.shop), .owner = t.id, .pos = t.pos, .reach = if (p.provider == p.range) t.range else p.provider, .height = t.terrain.height + p.height, .camo = t.camo, .supplies = p.supplies, .through = p.through });
        var mom: u32 = none;
        if (p.momentum) |spec| {
            mom = @intCast(s.momentum.items.len);
            var value = spec;
            if (s.previous(t, 0, false)) |slot| {
                const w = s.source.?;
                const old = w.data.weapons[slot].momentum;
                if (old != none) {
                    const saved = w.momentum[old];
                    value.amount = saved.amount;
                    value.pending = saved.pending;
                    value.stacks = saved.stacks;
                    value.quiet = saved.quiet;
                    value.opening = saved.opening;
                }
            }
            if (s.m.ready_for_round) {
                // DruidOfWrathBuff.OnRoundStart (104eeb0). The first
                // real hit clears the extended idle timeout.
                const opening = support.wrathStart(s.m, t);
                if (opening > 0) {
                    value.amount = opening;
                    value.quiet = 0;
                    value.opening = true;
                    value.advance();
                }
            }
            try s.momentum.append(a, value);
        }
        const prior_controller = s.previous(t, 0, false);
        const aircraft = if (p.aircraft) |cfg| try s.wing(t, cfg, t.mode orelse return error.InvalidTarget, 0, prior_controller) else none;
        if (t.trip) |trip| {
            if (aircraft == none) return error.MissingCarrier;
            s.wings.items[aircraft].delivery = trip.goal();
        }
        for (p.support.zones) |z| {
            // PCAT stores the zone's group, not the Ice:Regular:Arctic
            // and Ice:Regular:ArcticWind names used by PostDegrade.
            if (p.support.ice > 0) s.arctic_zones |= @as(u64, 1) << @intCast(z.group);
            try s.zones.append(a, .{ .pos = t.pos, .air = if (z.follow) aircraft else none, .group = @as(u64, 1) << @intCast(z.group), .include = z.include, .exclude = z.exclude, .invisible = z.invisible and !t.camo, .radius = if (z.bind) t.range + z.offset else z.radius, .scale = z.scale, .grow = z.grow });
        }
        var machine: u32 = none;
        if (p.scrapper) |item| {
            var spec = item;
            if (prior_controller) |prev| {
                const w = s.source.?;
                const old = w.data.weapons[prev];
                if (old.scrapper != none) spec.initial = w.scrappers[old.scrapper].save();
                if (aircraft != none and old.air == none) spec.initial.direction = .{ .y = 1 };
            }
            spec.weapon = @intCast(s.list.items.len);
            machine = @intCast(s.machines.items.len);
            try s.machines.append(a, spec);
        }
        if (p.sky) |cfg| if (cfg.camo) {
            try s.zones.append(a, .{ .pos = t.pos, .group = 0, .radius = t.range, .exclude = 0, .include = 0, .invisible = false, .scale = 1, .grow = false, .camo_block = true });
        };
        if (p.forest) |spec| {
            const plant = t.forest.?;
            try s.forests.append(a, .{ .slot = @intCast(s.list.items.len), .limit = spec.limit, .growth = spec.growth, .step = spec.step, .rings = plant.rings, .areas = spec.areas, .initial = plant.state });
        }
        var grave: u32 = none;
        var levels: u32 = 0;
        if (p.support.grave) for (p.weapons) |part| {
            const wave = input.attacks[part.attack].get(.undead) orelse continue;
            if (wave.prince) continue;
            grave = s.graves;
            s.graves += 1;
            levels = wave.damage_cap;
            break;
        };
        if (t.weapon_order.len != 0 and t.weapon_order.len == p.weapons.len)
            try s.reordered.append(a, .{ .first = @intCast(s.list.items.len), .slots = t.weapon_order });
        var squadron_index: usize = 0;
        for (p.weapons, 0..) |normal, i| {
            var part = normal;
            if (t.focus and i == 0) if (p.sky) |cfg| {
                part.attack = cfg.long orelse part.attack;
            };
            const attack = &input.attacks[part.attack];
            if (t.temple.count != 0 and attack.airborne) {
                if (squadron_index >= p.fleet.len) return error.InvalidTemple;
                const squadron_spec = p.fleet[squadron_index];
                squadron_index += 1;
                const launch_slot: u32 = @intCast(i);
                var interval: f32 = @floatFromInt(squadron_spec.interval);
                if (s.m.team.unique > 0) interval /= 1 + @as(f32, @floatFromInt(s.m.team.unique)) * s.m.data().knowledge.?.unique_bonus;
                const launch = try temple.launcher(s.m, @intFromFloat(@round(interval)));
                const old = s.previous(t, launch_slot, false) orelse none;
                try s.prior.append(a, if (old != none and s.source.?.data.weapons[old].attack == launch) old else none);
                try s.list.append(a, .{ .owner = t.id, .generation = t.generation, .slot = launch_slot, .attack = launch, .pos = t.pos, .height = t.terrain.height, .mode = .First, .income = s.income, .ready = 0, .muted_until = t.temple.until +| @as(u32, @intFromBool(t.temple.pending)) });
                continue;
            }
            if ((attack.airborne and aircraft == none) or attack.has(.undead) and grave == none or
                (attack.has(.capture) or attack.has(.scrap)) and machine == none or
                (attack.has(.falcon) and t.handler == null)) return error.MissingController;
            const key: u32 = @intCast(i);
            const original = effects.count;
            defer effects.count = original;
            if (i == 0) try t.temple.effects(&effects);
            try t.temple.transform(i == 0, &effects);
            var pos = t.pos;
            var height = t.terrain.height;
            if (t.terrain.water) height += p.support.water_height;
            var muted = if ((t.lifted and !t.passenger) or t.transform_at != 0) none else @max(t.temple.until +| @as(u32, @intFromBool(t.temple.pending and i != 0)), s.m.abilities.paused(t.id, false));
            var nest: ?@import("../towers/falcon.zig").Nest = null;
            if (p.handler) |*cfg| if (i < cfg.pets.len) {
                const spec = &cfg.pets[i];
                const pet = &t.handler.?.pets[spec.path].?;
                if (pet.parent != null) {
                    muted = none;
                } else {
                    try @import("../towers/handler.zig").locate(s.m, a, t.handler.?, spec.path, pet);
                    pos = pet.pos;
                    height = pet.height;
                    if (attack.get(.falcon)) |rule| nest = try @import("../towers/handler.zig").nest(s.m, t, a, rule, s.source);
                    try @import("../towers/handler.zig").scale(cfg, spec, pet, &effects);
                    try s.m.team.petRate(s.m, t, spec.path, &effects);
                }
            };
            const sites: []const @import("../bloons/bloon.zig").Point = for (t.patterns) |pattern| {
                if (pattern.slot == key) break try pattern.targets(s.m, a);
            } else &.{};
            var change: variants.Change = .{ .grave = levels };
            // SupportStackingRange.Mutate (10ba5d0) extends a single
            // TravelStrait per AttackModel, shared by its weapon list.
            const stacking = for (effects.slice()) |effect| {
                if (effect.kind == .stack) break true;
            } else false;
            if (stacking and i != 0 and attack.lifespan > 0 and attack.attack_name.len != 0) {
                for (p.weapons[0..i]) |prior| {
                    const other = &input.attacks[prior.attack];
                    if (other.lifespan > 0 and std.mem.eql(u8, other.attack_name, attack.attack_name)) {
                        change.secondary_travel = true;
                        break;
                    }
                }
            }
            if (part.local) change.local = p.range;
            if (part.inherit) change.inherit = input.attacks[p.weapons[0].attack].eject;
            for (p.support.links) |q| {
                if (q.slot != key) continue;
                if (q.paired) change.paired_radius = t.range + q.offset else change.radius = t.range + q.offset;
            }
            if (t.temple.count != 0 and attack.value(.sentries).len != 0) {
                var avatar: variants.Effects = .{};
                const child_id = attack.value(.sentries)[0].attack;
                // TCBOOMutator (15847a0) checks attack names recursively,
                // including the summoned avatar's own primary weapon.
                try t.temple.transform(std.mem.eql(u8, input.attacks[child_id].attack_name, "AttackModel_Attack_"), &avatar);
                const bonus = try temple.childEffects(s.m, t, &avatar);
                if (bonus != 0) try avatar.add(.range, bonus);
                change.avatar = try s.m.bank.derive(s.m.storage.allocator(), input.attacks, child_id, .{}, avatar.slice());
            }
            const derived = try s.m.bank.derive(s.m.storage.allocator(), input.attacks, part.attack, change, effects.slice());
            // A merge upgrades the live pet. Keep an outstanding throw
            // on the same path, but never transfer it between pets.
            var prior = s.previous(t, key, true) orelse none;
            if (prior == none and p.handler != null and i < p.handler.?.pets.len) {
                if (s.previous(t, key, false)) |prev| {
                    const old = s.source.?.data.weapons[prev];
                    if (std.mem.eql(u8, attack.attack_name, s.source.?.attack(old.attack).attack_name)) prior = prev;
                }
            }
            const continued = if (prior == none) s.continuation(t, key, attack) else null;
            const period = s.m.bank.get(input.attacks, derived).period;
            // Weapon.UpdatedModel (f43470) recalculates the rate. Process
            // (f41f80) compares lastEmission + rateFrames against elapsed.
            // Keep explicit starting cooldowns and other deadline overrides.
            var ready = if (i == 0) t.ready else if (continued) |cycle| cycle.readyAtRate(period) else if (part.starting != 0) t.changed +| part.starting else 0;
            if (i != 0 and i < t.track_start.len and part.starting != 0 and attack.has(.supply) and
                (continued == null or continued.?.last_emission == 0))
                ready = @intCast(std.math.clamp(t.track_start[i] + period, 0, std.math.maxInt(u32)));
            if (i == 0 and prior == none and part.starting == 0) {
                if (prior_controller) |prev| {
                    const cycle = &s.source.?.cycles[prev];
                    if (cycle.ready == t.ready) ready = cycle.readyAtRate(period);
                }
            }
            if (prior != none) s.map[prior] = @intCast(s.list.items.len);
            try s.prior.append(a, prior);
            // The existing continuous plane controller processes once
            // before ParagonTower.Process (10833a0) deactivates it.
            const opening_flight = t.paragon != null and i == 0 and attack.airborne and attack.continuous and t.placed_round == s.m.number and s.m.tick == t.changed and aircraft != none and s.wings.items[aircraft].plane != null;
            try s.list.append(a, .{
                .owner = t.id,
                .air = aircraft,
                .guidance = t.guidance,
                .scrapper = machine,
                .stream = input.streams != null and i == 0 and attack.has(.line) and attack.value(.turn) > 0 and
                    t.tiers[0] >= 4 and std.mem.eql(u8, s.m.data().shop[t.shop].name, "DartlingGunner"),
                .generation = t.generation,
                .slot = key,
                .attack = derived,
                .muted_until = muted,
                .nest = nest,
                .sites = sites,
                .recipient = recipient,
                .grave = grave,
                .variants = if (recipient == none) null else try s.m.recipes.bind(s.m, t, s.allies.items[recipient], key, part.attack, derived, change, &effects),
                .gate = try s.m.bank.derive(s.m.storage.allocator(), input.attacks, part.gate, .{}, effects.slice()),
                // The original air attack keeps the movement registration
                // when a model update inserts another weapon ahead of it.
                .controller = i == (if (aircraft != none and t.weapon_order.len == p.weapons.len) t.weapon_order[0] else @as(u32, 0)),
                // RotateToPointer.Process (110b270) reads the tower's
                // pointer override independently of bloon priority.
                .mode = if (attack.value(.turn) > 0 and (t.mode == .Normal or t.mode == .Locked)) t.mode.? else part.priority orelse t.mode orelse .First,
                .pos = pos,
                .height = height,
                .income = s.income,
                .control = if (attack.value(.turn) > 0 or attack.has(.supply)) try s.pointer(t, key) else none,
                .momentum = mom,
                .marks = p.marks,
                .supplier = t.supplier,
                .not_before = if (opening_flight) 0 else if (t.paragon) |q| q.weaponStart(attack, t.pending_flagship) else 0,
                .prefer_marked = t.prefer_marked,
                .follow_cursor = @import("../towers/grants.zig").find(s.m, t.id, .pointer) != null,
                .ammo = if (t.magazine) |mag| mag.remaining else 0,
                .peels = if (p.farmer) |f| f.peels else 0,
                .preemptive_all = t.paragon != null,
                .preemptive = if (i == 0 and (t.paragon == null or t.mode != .Submerge)) try s.m.bank.derive(s.m.storage.allocator(), input.attacks, p.preemptive, .{}, effects.slice()) else none,
                .sky = p.sky,
                .shove = if (i == 0) p.shove else null,
                .fragments = t.fragments,
                .fragment_tier = t.tier(),
                .fragment_start = t.fragment_start orelse 0,
                .detects = t.camo,
                .zap = if (i == 0) if (@import("../towers/grants.zig").find(s.m, t.id, .zap)) |g| g.effect.zap else null else null,
                .checked = if (attack.value(.view) > 0) t.changed else null,
                .ready = if (opening_flight) 0 else ready,
                .dispenser = if (continued) |cycle| .{ .next = cycle.dispenser.next } else .{},
                .clip = if (i < t.first_bursts.len and t.first_bursts[i] != 0) attack.burst -| t.first_bursts[i] else 0,
                .timing = .{ .initial_lives = t.initial_lives, .loss_origin = t.loss_origin, .next_critical = if (t.crits.len != 0) t.crits[i] else 0 },
            });
        }
    }

    // Only previously launched fighters survive a rebind. Keep their
    // process registrations and remap shots before creating credit slots.
    fn fighters(s: *Slots) !void {
        const w = s.source orelse return;
        const bound = s.list.items.len;
        for (w.cycles[w.data.firing..], w.data.weapons[w.data.firing..], w.data.firing..) |*cycle, *slot, i| {
            const plane = cycle.plane orelse continue;
            if (!slot.controller) continue;
            // TowerExpireOnParentUpgraded.TowerUpgraded (10e3360)
            // removes the whole child, including its movement turn.
            const parent = for (s.list.items[0..bound]) |weapon| {
                if (weapon.owner == plane.parent and weapon.slot == slot.slot) break weapon;
            } else continue;
            if (plane.reset and parent.generation != slot.generation) continue;
            const cfg = s.m.bank.get(s.m.data().setup.attacks, parent.attack).getPtr(.carrier) orelse continue;
            const t = s.m.tower(plane.parent) orelse continue;
            const wing_id = try s.wing(t, cfg.config(), cfg.mode, 0, @intCast(i));
            for (cfg.weapons, i..) |part, j| {
                if (j >= w.cycles.len or w.cycles[j].plane != plane) return error.InvalidAircraft;
                var weapon = w.data.weapons[j];
                weapon.air = wing_id;
                weapon.pos = parent.pos;
                weapon.generation = parent.generation;
                weapon.mode = part.priority orelse if (cfg.sync_priority) parent.mode else cfg.mode;
                weapon.income = parent.income;
                weapon.attack = part.attack;
                weapon.gate = part.gate;
                s.map[j] = @intCast(s.list.items.len);
                try s.prior.append(s.alloc, @intCast(j));
                try s.list.append(s.alloc, weapon);
            }
        }
    }

    // A live shot or debuff may outlive an upgrade, a transformation or sale.
    fn owner(s: *Slots, index: u32) !u32 {
        if (s.map[index] != none) return s.map[index];
        const old = if (s.source) |w| w.data.weapons[index] else s.m.data().setup.weapons[index];
        const t = s.m.tower(old.owner);
        var item = model.Weapon{ .owner = old.owner, .attack = old.attack, .pos = old.pos, .mode = old.mode, .income = s.income, .ready = 0, .sold = t == null, .marks = old.marks };
        item.activation = old.activation;
        if (s.source) |w| {
            if (@import("../towers/heroes/hero.zig").Companion.get(s.m, index)) |c| {
                item.owner = c.key;
                item.sold = true;
            }
            const Phoenix = subtower.Phoenix;
            const key = Phoenix.weaponOwner(old, w.data.aircraft);
            if (key >= Phoenix.summon_base and key != old.owner) {
                item.owner = key;
                item.sold = true;
            }
        }
        if (t) |current| {
            item.mode = current.mode orelse item.mode;
            for (s.list.items) |q| if (q.owner == current.id and q.controller) {
                item.momentum = q.momentum;
                item.scrapper = q.scrapper;
                break;
            };
        }
        s.map[index] = @intCast(s.list.items.len);
        try s.list.append(s.alloc, item);
        return s.map[index];
    }

    noinline fn carry(s: *Slots, data: *model.Inputs) !void {
        const a = s.alloc;
        const w = s.source orelse {
            const shots = try a.dupe(model.ExistingShot, data.shots);
            for (shots) |*shot| shot.weapon = try s.owner(shot.weapon);
            data.shots = shots;
            return;
        };
        const live = try a.dupe(@import("../bloons/bloon.zig").Bloon, w.bloons.items);
        const grow_block: u32 = for (s.zones.items) |zone| {
            if (zone.grow) break @intCast(s.m.bank.statuses().len);
        } else none;
        for (live) |*b| {
            if (b.held_by != none) {
                const slot = w.data.scrappers[b.held_by].weapon;
                const owner_id = w.data.weapons[slot].owner;
                b.held_by = none;
                for (s.list.items) |item| if (item.owner == owner_id and item.controller) {
                    b.held_by = item.scrapper;
                    break;
                };
                if (b.held_by == none) {
                    b.pos = w.data.paths[b.path].point(w.caches[b.path], b.distance);
                    b.altitude = null;
                }
            }
            if (b.sky.len != 0) b.sky = try a.dupe(@import("../towers/sky.zig").Ailments, b.sky);
            b.lost = try a.dupe(u32, b.lost);
            b.ancestors = try a.dupe(u32, b.ancestors);
            b.checked = try b.checked.clone(a);
            if (b.knock) |*q| q.slot = try s.owner(q.slot);
            if (b.psi) |*held| held.slot = try s.owner(held.slot);
            if (b.barrage) |*active| active.slot = try s.owner(active.slot);
            const effects = try a.dupe(@import("../bloons/status.zig").Active, b.effects);
            var n: usize = 0;
            for (effects) |e| {
                effects[n] = e;
                if (e.weapon == none and e.spec == w.mutators.grow_block) {
                    if (grow_block == none) continue;
                    effects[n].spec = grow_block;
                } else effects[n].weapon = try s.owner(e.weapon);
                n += 1;
            }
            b.effects = effects[0..n];
            if ((b.zone_blocks_growth or n != effects.len) and grow_block == none) {
                b.zone_blocks_growth = false;
                @import("../bloons/status.zig").refresh(b, w);
            }
        }
        data.bloons = live;
        const sentries = try a.dupe(@import("../towers/sentry.zig").Unit, w.sentries.items);
        for (sentries) |*unit| unit.slot = try s.owner(unit.slot);
        data.sentries = sentries;
        const shots = try a.alloc(model.ExistingShot, w.shots.items.len + w.created.items.len);
        for (shots, 0..) |*out, i| {
            const queued = i >= w.shots.items.len;
            const shot = if (queued) w.created.items[i - w.shots.items.len] else w.shots.items[i];
            out.* = shot.save();
            out.weapon = try s.owner(shot.weapon);
            out.queued = queued;
        }
        data.shots = shots;
    }

    fn cycles(s: *const Slots, world: *World) !void {
        const source = s.source orelse return;
        for (s.prior.items, 0..) |id, index| {
            if (id == none) {
                const slot = world.data.weapons[index];
                if (world.attack(slot.attack).has(.orbit_display)) {
                    // Orbit.UpdatedModel (107f140) replaces the blades
                    // without resetting the controller's rotation.
                    for (source.data.weapons[0..source.data.firing], 0..) |old, j| {
                        if (old.owner == slot.owner and source.attack(old.attack).has(.orbit_display)) {
                            world.cycles[index].blades = source.cycles[j].blades;
                            break;
                        }
                    }
                }
                continue;
            }
            const c = &world.cycles[index];
            const bird = c.bird;
            c.* = source.cycles[id];
            // At a new round the ground weapon precedes every new spawn.
            if (s.m.ready_for_round and !s.m.active and world.data.weapons[index].air == none and world.data.weapons[index].orbit == null) c.child = .absent;
            if (c.plane) |previous_plane| {
                if (world.data.weapons[index].controller) {
                    c.plane = try s.alloc.create(@TypeOf(previous_plane.*));
                    c.plane.?.* = previous_plane.*;
                } else c.plane = world.cycles[index - 1].plane;
            }
            // A support update can change the base rate without replacing
            // the weapon. Keep the last emission and any pending windup.
            const weapon = world.data.weapons[index];
            // SpawnDart (f42d40) samples LeakDangerAttackSpeed (fa0dc0).
            // Neither a round boundary nor a path change (12b8b00) is a
            // Weapon.UpdatedModel (f43470). Process (f41f80) still tests
            // the previous emission's rate until the attack changes.
            const weapons = @import("../towers/weapon.zig");
            const preserve_rate = source.data.weapons[id].attack == weapon.attack and
                weapons.leakSensitive(world.attack(weapon.attack));
            if (weapon.variants == null and !preserve_rate) weapons.refreshRate(c, world, weapon);
            // EmissionCamoIfTargetIsCamo.UpdatedModel (f29780).
            if (source.data.weapons[id].attack != weapon.attack) c.camo_clone = false;
            c.spent_ammo = 0;
            c.bird = bird;
            const a = s.alloc;
            if (c.dispenser.order) |order| {
                // Attack.UpdatedModel (10da040) refreshes the path cache.
                // TrackTargetSupplier.ThrowCacheUpdated (1134800) retains
                // currentPoint while requesting a new shuffled order.
                // Frostbite (1156320, 1177c10) changes the projectile
                // variant without rebuilding the Icewall track supplier.
                const prior = source.data.weapons[id];
                const same_track = if (world.attack(weapon.attack).get(.supply)) |rule|
                    rule.active and prior.generation == weapon.generation
                else
                    false;
                c.dispenser.order = if (prior.attack != weapon.attack and !same_track)
                    null
                else
                    try a.dupe(u32, order);
            }
            if (c.drag != null) world.dragging = true;
        }
    }
};

pub fn build(m: *Match, a: Allocator, old: ?*const World) !World {
    const d = m.data();
    var data = d.setup;
    m.bank.base_specs = data.effects;
    data.frame = m.frame;
    data.tick = m.tick;
    data.clock = m.clock;
    data.rng = m.rng;
    data.lives = m.lives;
    data.cash = m.cash;
    data.shield = m.shield;
    data.extra_shield = m.extra_shield;
    data.leaked = m.leaked;
    data.next_bloon = m.next_bloon;
    data.next_shot = m.next_shot;
    data.pointer = m.cursor orelse .{};
    const number = m.spawning();
    data.late_round = number > 80;
    if (d.progressive) data.layers = try rounds.scale(a, data.layers, d.info, d.children_first, d.super_tag, number);
    const paths = try a.dupe(track.Path, data.paths);
    data.paths = paths;
    if (number - d.start < d.rounds.len) {
        const round = d.rounds[number - d.start];
        data.pop_income = round.income * m.powers.popScale();
        data.economy.reward = round.reward;
        if (m.ready_for_round or (m.active and m.maps.reroute)) {
            // Spawner.AddEmissions (12b14c0) offsets the next wave by the
            // current tick inside OnRoundEmissionEnd (bf4fc0). Boss waves
            // can instead start on the next tick of the same command.
            const origin = m.tick - m.frame;
            const start = if (data.boss_stages.len == 0 and m.overlap.spawned == 0)
                origin
            else if (!m.ready_for_round)
                old.?.data.economy.first -| 1
            else if (data.boss_stages.len != 0 and m.frame != 0)
                m.tick + 1
            else
                m.tick;
            const schedule = try rounds.Schedule.build(a, d.split, paths, data.layers, number, round.groups, start);
            if (start > origin) for (@constCast(schedule.entries)) |*entry| {
                entry.frame += start - origin;
            };
            var first: usize = 0;
            while (first < schedule.entries.len and schedule.entries[first].frame <= m.frame) first += 1;
            data.schedule = schedule.entries[first..];
            data.economy.first = schedule.first;
            data.economy.duration = schedule.duration;
            d.split.markActive(paths, number);
        } else if (old) |w| {
            if (m.active) {
                data.schedule = try a.dupe(model.Spawn, w.data.schedule[w.cursor..]);
                data.economy.first = w.data.economy.first;
                data.economy.duration = w.data.economy.duration;
            }
            for (paths, w.data.paths) |*to, from| to.active = from.active;
        }
    }
    try farmSchedule(m, a, old, &data.economy);
    const count = if (old) |w| w.data.weapons.len else data.weapons.len;
    var slots = Slots{ .alloc = a, .m = m, .source = old, .map = try a.alloc(u32, count), .income = data.pop_income };
    @memset(slots.map, none);
    try slots.early(&data);
    for (m.towers.items) |*t| try slots.add(t);
    for (m.towers.items) |*t| try slots.squadron(t);
    if (m.wing_sequence != 0) try @import("../towers/air/wingmonkey.zig").group(a, slots.wings.items);
    data.scrappers = slots.machines.items;
    data.firing = @intCast(slots.list.items.len);
    try @import("../towers/abilities/casting.zig").timers(m, a, &data, slots.list.items);
    try slots.fighters();
    for (slots.wings.items, 0..) |*setup, j| {
        if (setup.heli != null and setup.drone == null and j < setup.initial.drone.entered.len) setup.initial.drone.ordinal = @intCast(j);
    }
    data.aircraft = slots.wings.items;
    var rods: std.ArrayList(@import("../towers/sky.zig").Rod) = .empty;
    if (old) |source| for (source.rods.items) |item| {
        var rod = item;
        rod.slot = try slots.owner(item.slot);
        try rods.append(a, rod);
    };
    var hexes: std.ArrayList(@import("../towers/heroes/hex.zig").Jump) = .empty;
    if (old) |source| for (source.hexes.items) |entry| {
        var jump = entry;
        jump.slot = try slots.owner(entry.slot);
        try hexes.append(a, jump);
    };
    try slots.carry(&data);
    const production = try money.bind(m, a, &slots.list, &data.economy);
    if (d.powers.len != 0) try @import("../powers/power_inventory.zig").bind(a, &slots.list, d.powers, slots.income);
    if (m.maps.power.device) |*actor| {
        actor.slot = none;
        if (m.tower(actor.owner)) |tower| {
            for (slots.list.items, 0..) |item, i| {
                if (item.owner != actor.owner) continue;
                actor.slot = @intCast(i);
                break;
            } else {
                actor.slot = @intCast(slots.list.items.len);
                try slots.list.append(a, .{ .owner = tower.id, .attack = @import("../maps/map_actor.zig").attack(actor.*), .mode = .Close, .pos = tower.pos, .height = tower.terrain.height, .income = slots.income, .ready = 0 });
            }
        }
    }
    if (d.maps.shots.len != 0) {
        const map_owner = @import("../maps/map_fire.zig").owner;
        for (slots.list.items) |*item| {
            if (item.owner != map_owner) continue;
            item.sold = false;
            break;
        } else try slots.list.append(a, .{ .owner = map_owner, .attack = d.maps.shots[0].attack, .mode = .Strong, .pos = .{}, .income = slots.income, .ready = 0 });
    }
    if (d.maps.freeze != null or d.maps.events.len != 0) for (slots.list.items[0..data.firing]) |*weapon| {
        const t = m.tower(weapon.owner) orelse continue;
        if (@import("../maps/maps.zig").blocked(m, t)) weapon.muted_until = none;
    };
    if (data.encounters.len != 0) for (slots.list.items) |*weapon| {
        const t = m.tower(weapon.owner) orelse continue;
        weapon.category = d.shop[t.shop].category;
    };
    data.weapons = slots.list.items;
    data.controls = slots.controls.items;
    data.momentum = slots.momentum.items;
    data.providers = slots.providers.items;
    // ActivateSlowZoneOnAbility (1143090, 11439b0) affects new entrants
    // as well as existing bloons. The three filters share a mutation ID.
    for (m.abilities.slots.items) |*slot| {
        if (slot.timer.until <= m.clock) continue;
        for (slot.spec.effects) |e| if (e == .eclipse) {
            const t = m.tower(slot.owner) orelse continue;
            const z = e.eclipse;
            try slots.zones.append(a, .{ .pos = t.pos, .until = slot.timer.until, .group = 1 << 63, .include = z.include, .exclude = z.exclude, .radius = z.radius, .scale = z.scale, .grow = false, .invisible = false });
        };
    }
    data.zones = slots.zones.items;
    data.effects = m.bank.statuses();
    data.forests = slots.forests.items;
    data.allies = slots.allies.items;
    // World construction and slot population are cold, large routines.
    // Keep their allocation and error paths out of this caller's IR.
    var w = try @call(.never_inline, World.initBound, .{ a, data, m.catalog.caches, m.catalog.last_unique, if (old) |source| &source.process_list else null });
    w.targets.arctic_zones = slots.arctic_zones;
    w.cursor_active = m.cursor != null;
    for (slots.reordered.items) |group| {
        const start = group.first - data.early;
        for (group.slots, 0..) |slot, j| w.weapon_order.slots[start + j] = group.first + slot;
    }
    if (old) |source| {
        w.process_list.rebind(slots.map, @intCast(slots.prior.items.len));
        w.weapon_order.restore(source.weapon_order, source.data.weapons, data.weapons);
        w.factory = try source.factory.clone(a);
        w.brackets = try source.brackets.clone(a);
        w.targets.only_moabs = source.targets.only_moabs;
        w.targets.only_camo = source.targets.only_camo;
        w.targets.zones = try source.targets.zones.clone(a);
        w.targets.charges.counters = try source.targets.charges.counters.clone(a);
        @memcpy(w.collision_axes, source.collision_axes);
        w.collisions = try source.collisions.clone(a);
        w.shot_factory = try source.shot_factory.clone(a);
        for (w.shots.items, source.shots.items) |*current, previous| {
            current.factory_slot = previous.factory_slot;
            if (previous.scatter) |points| current.scatter = try a.dupe(@import("../towers/supply.zig").Spot, points);
            // Orbit projectiles share the damaging slot for ownership.
            // Keep the display index across live rebinds and forks so
            // these actors never enter normal projectile collision.
            current.orbit_index = previous.orbit_index;
            current.shred_hit = previous.shred_hit;
        }
    }
    if (data.encounters.len != 0) try @import("../boss/state.zig").restore(&w.boss, m, &w, old);
    if (d.progressive and w.boss.event.current != none and m.ready_for_round and m.frame != 0) if (old) |previous| {
        // AutoStartNextRound (1289630) precedes the final frame sample.
        // Keep its old layer values through that sample. Surviving clones
        // retain their old speed until a model update replaces the clone.
        for (w.bloons.items) |*b| {
            const layer = previous.data.layers[b.layer];
            const next = w.data.layers[b.layer];
            if ((layer.speed == next.speed and layer.hp == next.hp) or w.boss.cloned_speed.contains(b.id)) continue;
            try w.boss.cloned_speed.put(a, b.id, .{ .layer = b.layer, .speed = layer.speed, .previous_hp = layer.hp });
            if (b.speed == null and layer.speed != next.speed) b.speed = layer.speed;
        }
        w.boss.next_layers = w.data.layers;
        w.data.layers = try a.dupe(model.Layer, previous.data.layers);
    };
    try @import("../towers/air/door_gunner.zig").bind(m, &w, slots.list.items[0..data.firing]);
    w.map_speed = m.maps.gizmos.speed;
    try m.powers.slowBloons(a, &w.data);
    w.map_counters = m.maps.fire.counters;
    if (m.maps.power.chip != null) w.map_power = &m.maps.power;
    if (m.maps.power.device) |*actor| if (actor.slot != none) {
        w.map_actor = actor;
    };
    if (m.overlap.spawned != 0) {
        w.overlap = &m.overlap;
        for (m.overlap.pending.items) |*r| r.income = d.rounds[r.n - d.start].income * m.powers.popScale();
        // OnRoundEmissionEnd (bf4fc0) starts a wave within Simulate's
        // process pass (bf99d0). Keep Weapon.Process (f41f80) events for
        // this tick through the rebind, without counting them twice.
        if (m.active) if (old) |previous| {
            w.fires = try previous.fires.clone(a);
            for (w.fires.items) |*fire| {
                if (fire.companion != none) fire.companion = slots.map[fire.companion];
            }
        };
    }
    if (d.split.connected) {
        w.junctions = try a.alloc(track.Cursor, paths.len);
        if (old) |previous| {
            @memcpy(w.junctions, previous.junctions);
            if (m.ready_for_round) for (w.junctions) |*cursor| cursor.reset();
        } else @memset(w.junctions, .{});
    }
    w.squadrons = slots.groups.items;
    w.primordial = m.primordial;
    w.variants = m.bank.values.items;
    w.economy.production = production;
    var increases: std.ArrayList(@import("state/economy.zig").Economy.CashIncrease) = .empty;
    const Provider = @import("state/economy.zig").Economy.Provider;
    var providers_by_id: std.AutoHashMapUnmanaged(i64, *Provider) = .empty;
    for (m.towers.items) |*t| {
        if (t.pop == 1) continue;
        const own = m.profile(t).support.cash;
        if (own != 0) try increases.append(a, .{ .target = t.id, .source = try providerFor(a, &providers_by_id, t), .multiplier = own });
        const selected = support.Selection.choose(m, t);
        if (selected.failure) |err| return err;
        for (selected.items[0..selected.count]) |buff| {
            if (buff.kind != .pop) continue;
            providers: for (m.towers.items) |*provider| {
                for (m.profile(provider).support.buffs) |*b| {
                    if (b != buff) continue;
                    try increases.append(a, .{ .target = t.id, .source = try providerFor(a, &providers_by_id, provider), .multiplier = b.value });
                    break :providers;
                }
            }
        }
    }
    w.economy.increases = increases.items;
    for (m.towers.items) |*t| if (m.profile(t).support.resistance) |r| {
        if (w.resistance == null or r.chance > w.resistance.?.chance) w.resistance = r;
    };
    try @import("../towers/heroes/benjamin.zig").bind(m, &w);
    try @import("../towers/abilities/blades.zig").bind(&w, m);
    try @import("../towers/heroes/vigilante.zig").bind(&w, m);
    @import("../bloons/leak.zig").bind(m, &w);
    w.corvus = m.corvus;
    if (w.corvus) |*manager| {
        manager.slot = @import("../towers/abilities/casting.zig").primary(w.data.weapons[0..w.data.firing], manager.id) orelse return error.MissingSpirit;
        const t = m.tower(manager.id) orelse return error.MissingSpirit;
        manager.mode = t.mode orelse .First;
        manager.reach = t.range;
        manager.camo = t.camo;
    }
    w.rods = rods;
    w.hexes = hexes;
    if (old) |source| {
        for (source.wards.items) |ward| {
            if (m.tower(ward.owner) != null and ward.end > m.clock) try w.wards.append(a, ward);
        }
        if (source.blast) |blast| if (blast.until > m.clock and m.tower(blast.owner) != null) {
            w.blast = blast;
        };
        if (source.spikes) |s| if (m.tower(s.owner) != null) {
            w.spikes = try s.copy(a, try slots.owner(s.slot));
        };
        if (source.carpet) |r| if (m.tower(r.owner) != null) {
            w.carpet = r;
            w.carpet.?.slot = try slots.owner(r.slot);
        };
        if (source.strike) |c| if (m.tower(c.owner) != null) {
            w.strike = c;
            w.strike.?.slot = try slots.owner(c.slot);
        };
        if (source.single_out) |c| if (m.tower(c.owner) != null) {
            w.single_out = c;
            w.single_out.?.slot = try slots.owner(c.slot);
        };
        w.gust_until = source.gust_until;
        w.charged_until = source.charged_until;
    }
    try @import("../towers/necro.zig").bind(&w, slots.graves, old);
    // Cleared after restoration. These slices may borrow the previous arena.
    for (slots.machines.items) |*machine| machine.initial.queue = &.{};
    w.data.shots = &.{};
    w.data.bloons = &.{};
    w.data.sentries = &.{};
    w.data.economy.pickups = &.{};
    w.data.economy.loans = &.{};
    w.active = m.active;
    try w.weapon_order.includeActivated(a, w.data.weapons, data.early);
    try slots.cycles(&w);
    for (w.data.weapons[0..data.firing], 0..) |part, i| {
        // TranceTotemSpawner.Process (10e7b80) creates the separate
        // tower on its first turn. Tier three fires from the parent.
        if (w.attack(part.attack).has(.trance)) {
            const t = m.tower(part.owner) orelse continue;
            if (t.tiers[2] >= 4 and w.cycles[i].companion.born == null)
                w.cycles[i].companion.born = w.tick + 1;
            continue;
        }
        if (part.orbit != null and w.attack(part.attack).value(.magus) == .phoenix) {
            w.cycles[i].companion.born = part.not_before;
            continue;
        }
        // ComancheDefence.Process (1039080) creates a tower per heli.
        // Its weapon slots share a birth tick across rebindings.
        if (part.air != none and w.data.aircraft[part.air].reinforcement) {
            if (w.cycles[i].companion.born == null) w.cycles[i].companion.born = w.tick;
            continue;
        }
        if (part.air == none or w.data.aircraft[part.air].plane == null) continue;
        const t = m.tower(part.owner) orelse continue;
        if (t.temple.count != 0) {
            temple.bindSpectre(&w, i);
            continue;
        }
        if (m.geraldo.ground(part.slot) != null and w.cycles[i].companion.born == null) {
            w.cycles[i].companion.born = w.tick;
            continue;
        }
        if (w.cycles[i].companion.born != null) continue;
        if (m.profile(t).drones == null) continue;
        if (part.slot >= 0x10000000) {
            w.cycles[i].companion.born = w.tick;
            try w.process_list.register(.{ .child_weapon = @intCast(i) });
            w.cycles[i].child = .ready;
        } else if (old) |src| for (src.data.weapons[0..src.data.firing]) |prev| {
            if (prev.slot >= 0x10000000 and prev.owner == part.owner and prev.air != none and src.data.aircraft[prev.air].plane != null) {
                w.cycles[i].companion.born = w.tick + 1;
                break;
            }
        };
    }
    if (m.geraldo.units.items.len != 0) for (w.data.weapons[0..data.firing], 0..) |part, i| {
        if (part.orbit == null or w.cycles[i].companion.born != null) continue;
        for (m.geraldo.units.items) |u| if (u.kind == .BottleHotSauce and u.key == part.slot) {
            w.cycles[i].companion.born = w.tick;
            for (w.data.weapons[0..data.firing], 0..) |parent, j| if (parent.owner == u.owner) {
                // TrackTargetSupplier.ThrowCacheUpdated (1134800).
                w.cycles[j].dispenser.order = null;
            };
            break;
        };
    };
    // Simulation.FlushProcessList (bf18c0) appends purchases behind
    // older bloons. Reuse the ordered turn used for summoned weapons.
    if (m.active and m.frame != 0) for (w.weapon_order.slots) |i| {
        const part = &w.data.weapons[i];
        if (i < data.early or part.air != none or w.cycles[i].child != .absent) continue;
        if (part.scrapper != none or part.nest != null or part.momentum != none or part.sky != null or part.activation != null) continue;
        const t = m.tower(part.owner) orelse continue;
        // MorphMutator.Mutate (15e39d0) also installs new attacks.
        const restored = slots.prior.items[i] == none and t.morph == null and slots.previous(t, 0x40000000, false) != null;
        if (t.morph == null and !restored and (!t.mid_round or t.placed_round != m.number)) continue;
        // Expiry occurs during a locked pass. The replacement enters
        // the process list on the following frame.
        if (restored) w.cycles[i].ready = @max(w.cycles[i].ready, m.tick +| 2);
        try w.process_list.register(.{ .child_weapon = i });
        w.cycles[i].child = .ready;
    };
    // AbilityCreateTower.Activate (1121710) registers the summoned child
    // between turns, after older bloons but before the next tick starts.
    for (w.data.weapons[0..data.firing], 0..) |part, i| {
        if (w.cycles[i].child != .absent or (part.orbit == null and (part.air == none or w.data.aircraft[part.air].circle == null))) continue;
        if (subtower.Phoenix.find(m, subtower.Phoenix.weaponOwner(part, w.data.aircraft)) == null) continue;
        try w.process_list.register(.{ .child_weapon = @intCast(i) });
        w.cycles[i].child = .ready;
    }
    for (m.towers.items) |*t| if (m.profile(t).streak) |rule| {
        w.streak = .{ .id = t.id, .rule = rule };
        if (old) |source| if (source.streak) |prev| if (prev.id == t.id) {
            w.streak = prev;
        };
    };
    for (m.towers.items) |*t| if (m.profile(t).magus) |*cfg| {
        w.magus = .init(t.id, cfg);
        if (old) |source| if (source.magus) |prev| if (prev.owner == t.id) {
            w.magus = prev;
        };
    };
    try @import("../economy/resupply.zig").bind(&w, m, old);
    for (m.towers.items) |*t| if (m.profile(t).hooks) |*pool| {
        const slot = @import("../towers/abilities/casting.zig").primary(w.data.weapons[0..w.data.firing], t.id) orelse return error.MissingHook;
        const bound = try @import("../towers/grapple.zig").bind(m, &w, pool);
        var hooks = @import("../towers/grapple.zig").Manager{ .pool = bound, .slot = slot, .owner = t.id, .camo = t.camo };
        if (old) |source| if (source.hooks) |prev| if (prev.owner == t.id) {
            hooks.ready = prev.ready;
            hooks.left = prev.left;
        };
        w.hooks = hooks;
    };
    if (m.data().geraldo != null) {
        try @import("../towers/abilities/idol.zig").bind(&w, &m.geraldo, old);
        try @import("../towers/rabbit.zig").bind(&w, m, old);
    }
    for (w.cycles[0..data.firing], 0..) |*cycle, i| {
        // ChurchillBaseRotation.Attatched (1032bd0) binds the main attack.
        const part = &w.data.weapons[i];
        if (part.controller and part.slot == 0 and cycle.chassis == null) {
            if (m.tower(part.owner)) |t| {
                const name = d.shop[t.shop].name;
                if (std.mem.eql(u8, name, "CaptainChurchill")) cycle.chassis = .{};
                // PCAT stores the XY offset. Brickell's gun transform
                // also carries AttackModel.offsetZ above the water.
                if (std.mem.eql(u8, name, "AdmiralBrickell")) cycle.chassis = .{ .height = 18.2 };
                if (t.paragon != null and std.mem.eql(u8, name, "DartMonkey")) {
                    // ChurchillBaseRotation.Process (1032f00) is also on
                    // the Apex Plasma Master. Start from the prior display.
                    const angle = if (slots.previous(t, 0, false)) |j| old.?.cycles[j].heading else 0;
                    cycle.chassis = .{ .angle = angle };
                    cycle.heading = angle;
                }
            }
        }
        cycle.ordinary = @import("../towers/weapon.zig").ordinary(&w, i);
    }
    try w.targets.coverage.prepare(&w);
    return w;
}
