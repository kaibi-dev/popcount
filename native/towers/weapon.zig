//! Attack targeting, throw windups and Weapon.SpawnDart cadence.
const std = @import("std");
const flight = @import("../combat/flight.zig");
const projectile = @import("../combat/projectile.zig");
const track = @import("../core/track.zig");
const model = @import("../catalog/model.zig");
const bloon = @import("../bloons/bloon.zig");
const emission = @import("../combat/emission.zig");
const damage = @import("../combat/damage.zig");
const Shot = projectile.Shot;
const EmissionTarget = flight.EmissionTarget;
const World = @import("../sim/world.zig").World;
const mixture = @import("mixture.zig");
const Vec = track.Vec;
pub const Signal = @import("../catalog/types/projectiles.zig").Weapon.Signal;
pub const Fire = @import("../sim/state/weapon.zig").Fire;

test "Mortar spread rounds the sampled radius before rotation" {
    var rng = @import("../core/random.zig").Stream.init(424242);
    // RandomTargetSpread.Emit on the first volley of the micro capture.
    for (0..36) |_| _ = rng.next();
    const offset = Vec.randomOffset(&rng, 18);
    try std.testing.expectEqual(@as(f32, 3.4812064), offset.x);
    try std.testing.expectEqual(@as(f32, 10.161585), offset.y);
}

const Target = struct {
    lost_during_windup: bool = false,
    retained: EmissionTarget = .{},
    ally: i64 = 0,
    id: u32 = 0,
    pos: Vec,
    height: f32,
    rotation: ?f32 = null,
    camo: bool = false,
    index: ?usize = null,

    fn resolve(world: *const World, aim: bloon.Aim) ?Target {
        if (aim.point) |p| return .{ .pos = p.pos, .height = p.height, .rotation = p.rotation, .ally = p.ally };
        const i = world.indexOf(aim.id) orelse return null;
        const b = world.bloons.items[i];
        return .{ .id = b.id, .pos = b.pos, .index = i, .camo = world.data.layers[b.layer].camo, .height = @import("../bloons/geometry.zig").height(&b, world) };
    }
};

fn localOrigin(world: *const World, w: model.Weapon, a: *const model.Attack) Vec {
    const origin = a.get(.attack_origin) orelse return w.pos;
    var offset = Vec{ .x = origin.offset[0], .y = origin.offset[1] };
    if (!origin.independent) {
        if (@import("abilities/casting.zig").primary(world.data.weapons, w.owner)) |main| {
            const cycle = &world.cycles[main];
            // TransformBehavior.UpdatePositionFromParent (1378d80)
            // projects the mount height before rotating the XY offset.
            if (cycle.chassis) |base| {
                offset = offset.rotated(base.angle + base.offset);
                offset.y -= base.height / track.camera;
            } else offset = offset.rotated(cycle.heading);
        }
    }
    return w.pos.add(offset);
}

fn direction(world: *const World, w: model.Weapon, point: Vec) Vec {
    const a = world.attack(w.attack);
    var origin = localOrigin(world, w, a);
    if (world.cached) {
        // RotateToTarget.ApplyRotation (110ce60) can use the highest
        // throw marker. Pointer rotation has its own aiming height.
        const z: f32 = if (a.value(.turn) == 0) a.get(.aim_height) orelse 10 else 10;
        // ToDisplaySpace (1287fa0) and ToSimulationSpace (1288140)
        // each project the height before computing the aim vector.
        origin.y = origin.y + w.height / track.camera - (w.height + z) / track.camera;
    }
    return point.sub(origin);
}

pub const Cycle = @import("../sim/state/weapon.zig").Cycle;

const off_hand = "AttackModel_OffHandAttack_";

fn normalized(v: Vec) Vec {
    const length = @sqrt(v.len2());
    return if (length == 0) .{} else .{ .x = v.x / length, .y = v.y / length };
}

// TargetRightHand.GetTargets (1120490) queries both suppliers on the
// main attack. TargetLeftHand (1119930, 1119790) defaults to Strong
// and reads the aim assigned to its side of the combined direction.
fn handTargets(off: *Cycle, world: *World, w: model.Weapon, a: *const model.Attack) ?bloon.Aim {
    const last = off.signal;
    off.signal = null;
    const right = bloon.select(world, w, a, null, null) orelse return null;
    var other = w;
    other.mode = .Strong;
    const left = bloon.select(world, other, a, null, null) orelse return null;
    const r = world.bloons.items[world.indexOf(right.id).?].pos.add(right.offset).sub(w.pos);
    const l = world.bloons.items[world.indexOf(left.id).?].pos.add(left.offset).sub(w.pos);
    const swap = r.cross(w.pos.add(normalized(r.add(l))).sub(w.pos)) > 0;

    // RotateToMiddleOfTargets (110a530) runs during the main attack's
    // setup, while the off hand still tracks its previous live target.
    var facing = normalized(if (swap) l else r);
    if (last) |s| if (world.indexOf(s.aim.id)) |i| {
        facing = facing.add(normalized(world.bloons.items[i].pos.add(s.aim.offset).sub(w.pos)));
    };
    off.heading = facing.rotation();
    off.signal = .{ .tick = world.tick, .aim = if (swap) right else left };
    return if (swap) left else right;
}

fn alternate(self: *Cycle, world: *World, w: model.Weapon, a: *const model.Attack) ?bloon.Aim {
    for (world.data.weapons[0..world.data.firing], 0..) |*other, i| {
        if (other.owner != w.owner or world.attack(other.attack).value(.enables) != a.value(.requires)) continue;
        const primary = &world.cycles[i];
        const signal = primary.signal orelse continue;
        if (world.tick > signal.tick + 1) continue;
        if (a.value(.view) > 0) {
            if (self.checked == null or world.tick - self.checked.? > a.value(.view_refresh)) {
                const b = Target.resolve(world, signal.aim) orelse return null;
                const dir = direction(world, w, b.pos.add(signal.aim.offset)).rotated(a.mount + a.value(.view_offset));
                self.visible = bloon.select(world, w, a, .{ .dir = dir, .half = a.value(.view) * 0.5 }, null) != null;
                self.checked = world.tick;
                // FilterTargetAngleFilter copies both the time and the result
                // to sibling filters with shareFilterTargets enabled.
                for (world.data.weapons[0..world.data.firing], 0..) |*sibling, j| {
                    if (sibling.owner == w.owner and world.attack(sibling.attack).value(.view) > 0) {
                        world.cycles[j].checked = self.checked;
                        world.cycles[j].visible = self.visible;
                    }
                }
            }
            if (!self.visible) return null;
        }
        primary.signal = null;
        return signal.aim;
    }
    return null;
}

// ChangeProjectilePerEmit (f92310) and DuplicateProjectilePerEmit
// (f98000) advance only when the corresponding payload is emitted.
fn jetVolley(self: *Cycle, world: *World, source: model.Weapon, index: u32, base: *const model.Attack, target: Target, offset: Vec, side: u1) !void {
    var w = source;
    if (side == 1) w.attack = base.value(.other);
    const counter = &self.jet_count[side];
    // DuplicateProjectilePerEmit (f98000) counts both grenade emissions
    // during Flight Boost. The laser's swap counter advances once.
    counter.* +%= if (side == 1 and world.data.aircraft[source.air].jet.?.boost) @as(u32, 2) else 1;
    const cfg = world.attack(w.attack);
    if (cfg.value(.alternate) != model.none and counter.* % cfg.value(.swap_every) == 0) w.attack = cfg.value(.alternate);
    const a = world.attack(w.attack);
    try world.addShot(emit(world, w, index, a, target, offset, self.volley, 0, .{}));
    if (a.get(.duplicates)) |q| if (counter.* % q.interval == 0) {
        for (0..q.count) |n| {
            var extra = emit(world, w, index, a, target, offset, self.volley, 0, .{});
            const f = @as(f32, @floatFromInt(n)) / @as(f32, @floatFromInt(@max(1, q.count - 1)));
            extra.dir = extra.dir.rotated(-0.5 * q.angle).rotated(f * q.angle);
            try world.addShot(extra);
        }
    };
}

// RotateToTarget.Process (110d630) updates the display while throwing.
// ApplyRotation (110ce60) leaves it alone when the target vanishes.
// A simultaneous ally throw can still turn the owner in that interval.
fn trackThrow(self: *Cycle, world: *World, w: model.Weapon, aim: bloon.Aim) void {
    if (aim.point) |p| {
        if (p.ally == 0 or mixture.find(world, p.ally) == null) return;
        if (@import("abilities/casting.zig").primary(world.data.weapons, w.owner)) |main| {
            world.cycles[main].heading = p.rotation;
        }
    } else if (world.indexOf(aim.id)) |i| {
        const point = world.bloons.items[i].pos;
        // Weapon.Process (f41f80) stores the initial target separately
        // from the display heading used by RotateToTarget (110ce60).
        const attack = world.attack(w.attack);
        if (!attack.flags.aim_at_bloon or !attack.has(.post_bearing)) self.last_bloon_pos = point;
        self.heading = direction(world, w, point.add(aim.offset)).rotation();
        if (self.chassis) |*base| {
            base.offset = self.heading - base.angle;
            self.heading = base.angle + base.offset;
        }
    }
}

// These modifiers have enough state to repeat CalcRateFrames when
// a mutator changes between shots, without acquiring a new target.
pub fn leakSensitive(a: *const model.Attack) bool {
    const rules = a.get(.rules) orelse return false;
    return rules.factors.len == 1 and rules.factors[0].kind == .leak;
}

fn dynamicReload(w: model.Weapon, a: *const model.Attack) bool {
    return w.momentum != model.none or leakSensitive(a);
}

// Weapon.UpdatedModel (f43470) refreshes a live reload using the
// previous emission. Life loss alone does not trigger UpdatedModel.
pub fn refreshRate(self: *Cycle, world: *const World, w: model.Weapon) void {
    if (self.last_period == 0 or self.ready < self.last_period) return;
    const id = if (w.variants) |variants| variants[world.data.allies[w.recipient].state.mask()] else w.attack;
    const active = world.attack(id);
    const period = if (dynamicReload(w, active))
        @import("timing.zig").adjust(&self.timing, world, w, active, w.pos, 0, false).period
    else
        active.period;
    self.ready = self.readyAtRate(period);
    self.last_period = period;
}

// Only a stationary, bloon-targeting weapon can bypass fireAs on a range
// miss. Special suppliers, controllers and off-hand pairs need their turn.
pub fn ordinary(world: *const World, i: usize) bool {
    if (world.cycles[i].chassis != null or @import("paragon.zig").tracks(world.attack(world.data.weapons[i].attack))) return false;
    const w = &world.data.weapons[i];
    const a = world.attack(w.attack);
    if (i < world.data.early or w.air != model.none or w.variants != null or w.nest != null or
        w.scrapper != model.none or w.shove != null or w.sky != null or w.momentum != model.none or
        w.activation != null or w.orbit != null or w.grave != model.none or w.follow_cursor or
        w.gate != model.none or w.peels != 0 or w.marks or
        a.global or a.shared or a.airborne or a.continuous or a.reach < 0 or
        std.mem.eql(u8, a.attack_name, off_hand)) return false;
    // These extensions only affect launch, flight or impact. None changes
    // target acquisition, the reload clock, or the number of emissions.
    for (a.behaviors) |*behavior| switch (behavior.*) {
        .seek, .curve, .acceleration, .deceleration, .border, .screen_edge, .post_bearing, .aim_height, .zero_rotation, .moab_damage, .costs, .damage_growth, .size_growth, .push, .force_carry, .inner_ring, .clear_on_exit, .keep_empty, .cant_be_reflected => {},
        else => return false,
    };
    for (a.triggers) |rule| if (rule.kind == .scatter_exhaust) return false;
    if (w.controller and i + 1 < world.data.firing) {
        const next = &world.data.weapons[i + 1];
        if (next.owner == w.owner and std.mem.eql(u8, world.attack(next.attack).attack_name, off_hand)) return false;
    }
    return true;
}

// ChurchillBaseRotation.Process (1032f00) follows a snapshot of the
// main turret's bearing, then pauses for MAX_PAUSE_TIME (1033460).
fn turnChassis(self: *Cycle, clock: u32, active: bool) void {
    const base = &self.chassis.?;
    // RotateToTargetAttackOffset.SetRotation/Process (110cba0,
    // 110ca30) keeps the gun aimed for two seconds after firing.
    const fixed = base.height != 0 and clock <= self.last_emission + 120;
    if (base.height != 0 and !fixed) self.heading = base.angle;
    if (base.paused) |start| {
        if (clock -| start > 240 and active) base.paused = null;
        return;
    }
    const target = base.target orelse self.heading;
    if (base.target == null and base.angle == target) return;
    var delta = target - base.angle;
    delta = std.math.clamp(delta - @floor(delta / 360) * 360, 0, 360);
    if (delta > 180) delta -= 360;
    const angle = if (@abs(delta) < 0.5) target else base.angle + std.math.clamp(delta, -0.5, 0.5);
    base.angle = angle;
    if (!fixed) self.heading = angle + base.offset;
    base.target = target;
    if (angle == target or !active) {
        base.target = null;
        base.paused = clock;
    }
}

test "Brickell gun holds its bearing for two seconds before following the hull" {
    var cycle = Cycle{ .ready = 0, .volley = 0, .heading = 25, .chassis = .{ .height = 18.2 }, .last_emission = 100 };
    turnChassis(&cycle, 101, true);
    try std.testing.expectEqual(0.5, cycle.chassis.?.angle);
    try std.testing.expectEqual(25, cycle.heading);
    cycle.chassis.?.paused = 102;
    turnChassis(&cycle, 220, true);
    try std.testing.expectEqual(25, cycle.heading);
    turnChassis(&cycle, 221, true);
    try std.testing.expectEqual(0.5, cycle.heading);
}

test "Churchill turns toward a fixed bearing and carries a turret that lost its target" {
    var cycle = Cycle{ .ready = 0, .volley = 0, .heading = -1, .chassis = .{ .offset = -1 } };
    turnChassis(&cycle, 10, true);
    try std.testing.expectEqual(-0.5, cycle.chassis.?.angle);
    try std.testing.expectEqual(-1.5, cycle.heading);
    turnChassis(&cycle, 11, true);
    try std.testing.expectEqual(-1, cycle.chassis.?.angle);
    try std.testing.expectEqual(-2, cycle.heading);
    turnChassis(&cycle, 251, true);
    try std.testing.expectEqual(11, cycle.chassis.?.paused.?);
    turnChassis(&cycle, 252, false);
    try std.testing.expectEqual(11, cycle.chassis.?.paused.?);
    turnChassis(&cycle, 253, true);
    try std.testing.expectEqual(null, cycle.chassis.?.paused);
    turnChassis(&cycle, 254, true);
    try std.testing.expectEqual(-1.5, cycle.chassis.?.angle);
}

pub fn advance(self: *Cycle, world: *World, index: u32, forced: ?bloon.Aim) !void {
    const w = &world.data.weapons[index];
    const attack = world.attack(w.attack);
    if (self.ordinary and forced == null and self.delayed == null and self.sentry == model.none and
        self.plane == null and world.rabbit == null and world.corvus == null and world.streak == null and
        world.magus == null and w.controller and w.ammo == 0 and w.fragments.len == 0 and
        attack.burst == 1 and !attack.instant)
        return fireOrdinary(self, world, index, w, attack);
    if (self.chassis != null) {
        turnChassis(self, world.clock, world.targets.preferred(.{ .last = false, .exclude_camo = false, .exclude_moab = false }) != model.none);
    }
    if (attack.get(.orbit_display)) |display| try self.blades.process(world, index, display);
    // Rotation behaviors follow the frame target even during reload.
    if (self.tracked) |t| if (world.indexOf(t.id)) |j| {
        const point = world.bloons.items[j].pos.add(t.offset);
        if (attack.has(.rotate_air_unit) and w.controller) {
            @import("air/air.zig").faceTarget(world, w.*, attack, point);
        } else if (@import("paragon.zig").tracks(attack)) {
            if (@import("abilities/casting.zig").primary(world.data.weapons, w.owner)) |main| world.cycles[main].heading = direction(world, w.*, point).rotation();
        } else if (attack.value(.use_main_rotation)) {
            self.heading = direction(world, w.*, point).rotation();
            if (w.scrapper != model.none) world.scrappers[w.scrapper].direction = Vec.forward(self.heading);
        }
    };
    // Weapon.Emit (f40350) carries frameTarget.lastBloonPosition.
    // RotateToTarget updates it during windup. A parent-eject weapon
    // without that behavior keeps the position from the initial throw.
    if (self.pending) |aim| {
        if (!aimsFromEject(attack)) trackThrow(self, world, w.*, aim);
    }
    if (w.variants != null and w.momentum == model.none) refreshRate(self, world, w.*);
    // Static weapons have no per-tick work while reloading. Moving
    // mounts, charged beams, queued bursts and dispensers still update.
    if (world.tick < (if (self.pending != null) self.due else self.ready) and
        self.delayed == null and w.orbit == null and w.grave == model.none and w.activation == null and
        (world.rabbit == null or world.rabbit.?.slot != index))
    {
        const base = world.attack(w.attack);
        if (base.value(.spin) == 0 and base.value(.turn) == 0 and !base.has(.line) and !base.has(.supply)) return;
    }
    try fireAs(self, world, index, forced, w.*);
}

fn windup(self: *Cycle, world: *World, w: model.Weapon, selected: bloon.Aim, target: Target, frames: i32) void {
    if (target.index != null) self.last_bloon_pos = target.pos;
    self.pending = selected;
    self.pending_camo = target.camo;
    // Weapon.Process (f41f80) saves XYZ at animation start. The
    // display can continue turning after that position is stored.
    if (w.sky != null and world.attack(w.attack).has(.arrival)) self.last_point = .{ .pos = target.pos.add(selected.offset), .height = target.height, .rotation = self.heading };
    if (target.index) |i| self.pending_target = flight.capture(&world.bloons.items[i], world);
    trackThrow(self, world, w, selected);
    self.due = world.tick +| @as(u32, @intCast(frames));
}

// Keep the large special-weapon frame off both the miss and emission paths.
// A lost windup target still needs fireAs's retained-position semantics.
fn fireOrdinary(self: *Cycle, world: *World, index: u32, w: *const model.Weapon, a: *const model.Attack) !void {
    if (self.pending) |aim| {
        if (!aimsFromEject(a)) trackThrow(self, world, w.*, aim);
    }
    if (world.tick < (if (self.pending != null) self.due else self.ready) or
        world.tick < w.not_before or world.tick < self.psi_ready) return;
    self.initialized = true;
    var selected: bloon.Aim = undefined;
    var target: Target = undefined;
    if (self.pending) |aim| {
        target = Target.resolve(world, aim) orelse return fireAs(self, world, index, null, w.*);
        if (target.index == null or world.bloons.items[target.index.?].invulnerable)
            return fireAs(self, world, index, null, w.*);
        selected = aim;
        self.pending = null;
        self.pending_target = .{};
    } else {
        self.pending_target = .{};
        const aim = bloon.select(world, w.*, a, null, null);
        self.had_valid_target = aim != null;
        selected = aim orelse return;
        target = Target.resolve(world, selected) orelse return;
        self.last_emission = world.clock;
        self.ready = world.tick +| a.period;
        self.last_period = a.period;
        if (a.animation > 0) return windup(self, world, w.*, selected, target, a.animation);
    }
    try world.fires.append(world.alloc, .{ .owner = w.owner, .attack = w.attack, .rate = a.period, .offset = a.animation, .last = self.last_emission });
    self.clip = 0;
    self.fraction += a.missed_rate;
    while (true) {
        for (0..a.count) |i| {
            var shot = emit(world, w.*, index, a, target, selected.offset, self.volley, @intCast(i), .{});
            shot.pierce = self.timing.emittedPierce(shot.pierce);
            try world.addShot(shot);
        }
        self.volley += 1;
        if (self.fraction <= 1) break;
        self.fraction -= 1;
    }
}

// The first Weapon.Process (f41f80) runs before ParagonTower.Process
// (10833a0) pauses the tower for the sacrifice. Spin.Process (fb8010)
// keeps accumulating single-precision turns while firing is paused.
pub fn formingSpin(self: *Cycle, world: *World, index: u32, first: bool) !void {
    var w = world.data.weapons[index];
    const a = world.attack(w.attack);
    const spin = a.value(.spin);
    if (!a.continuous or spin == 0) return;
    if (!first) return advanceSpin(self, spin);
    w.not_before = 0;
    self.ready = world.tick;
    try fireAs(self, world, index, null, w);
}

fn advanceSpin(self: *Cycle, spin: f32) void {
    self.spin += spin;
    if (self.spin >= 360) self.spin -= 360;
}

pub fn fireAs(self: *Cycle, world: *World, index: u32, forced: ?bloon.Aim, weapon: model.Weapon) !void {
    var w = weapon;
    if (world.rabbit) |*rabbit| if (rabbit.slot == index) {
        if (!rabbit.update(world, &w)) return;
    };
    if (world.tick < w.not_before or world.tick < self.psi_ready) return;
    if (w.orbit) |o| {
        // OrbitingTower.Process (107f430) rotates around the parent.
        self.orbit = self.orbit.rotated(o.turn);
        w.pos = w.pos.add(o.offset).add(self.orbit.scaled(o.radius));
    }
    const coating = if (w.variants != null) &world.data.allies[w.recipient].state else null;
    if (coating) |state| w.attack = w.variants.?[state.mask()];
    if (w.grave != model.none)
        w.attack = @import("necro.zig").boosted(world, w);
    const a = world.attack(w.attack);
    if (a.value(.magus) != .any) {
        const manager = if (world.magus) |*q| q else return;
        if (w.owner != manager.owner or !manager.permits(a.value(.magus), world.clock)) return;
    }
    if (world.corvus) |*c| {
        if (index == c.slot) {
            if (c.haunted_mana != null or c.spells.active(.Recovery)) return;
            w.mode = .Strong;
        }
    }
    // Spin.Process (fb8010) advances the angle after this weapon's turn.
    const spin = a.value(.spin);
    defer if (spin != 0) advanceSpin(self, spin);
    if (a.has(.trance)) w.mode = .First;
    if (a.get(.submerged)) |submerge| if (submerge != (w.mode == .Submerge)) return;
    var awaiting_points = false;
    if (a.get(.supply)) |supply| {
        // TrackTargetSupplier.Process (11347d0) and TargetSelectedPoint.Process
        // (111c5b0) populate a new fallback or selected-point cache after
        // the first weapon check. A visible bloon can still take priority.
        awaiting_points = self.dispenser.order == null and (supply.fallback or (supply.targeting(w.mode) == .TargetSelectedPoint and supply.offset != 0));
        // TrackTargetSupplier.ThrowCacheUpdated (1134800) requests
        // fresh points on a model change, retaining currentPoint.
        const mask = if (coating) |state| state.mask() else 0;
        if (mask != self.supply_mask) self.dispenser.order = null;
        self.supply_mask = mask;
        try @import("supply.zig").prepare(&self.dispenser, world, w, a, index);
    }
    if (self.delayed) |*burst| {
        try @import("air/air.zig").advanceBurst(burst, world, index, w.air);
        if (burst.remaining == 0) self.delayed = null;
    }
    if (a.get(.line)) |line| self.beam.advance(line.speed);
    const control = if (w.control != model.none) &world.controls[w.control] else null;
    // SetTargetPosition (111d130) supplies the pointer override.
    // Mortar's first volley at the new point uses one SmoothDampAngle
    // step (110b270), even when the aim changed during reload.
    if (w.mode == .TargetSelectedPoint and a.has(.dispersion) and self.pending == null and self.ready > world.tick) return;
    var fixed = if (a.value(.turn) != 0 and w.mode != .TargetIndependant)
        @import("supply.zig").follow(control orelse return error.MissingPointer, world, w, a)
    else if (w.activation) |trigger|
        @import("abilities/ability.zig").aim(trigger, world, w)
    else
        null;
    const animation_done = self.pending != null;
    if (a.get(.undead)) |q| {
        if (w.grave == model.none) return error.InvalidGrave;
        return @import("necro.zig").emit(q, world, w, index, self);
    }
    if ((if (animation_done) self.due else self.ready) > world.tick) return;
    // BananaPeelLimitProjectile.FilterEmission (f8fca0) and
    // ProjectilesCreated (f8fe50) consume picked objects, not dollars.
    const peels = if (w.peels != 0) @import("../economy/farmer.zig").ammo(world, w.owner) orelse return else null;
    if (peels) |remaining| if (remaining.* < w.peels) return;
    self.initialized = true;
    if (a.value(.shark_launcher) and (self.drag != null or self.limited_until > world.tick or
        @import("shark.zig").traveling(world, w.owner))) return;
    if (a.continuous and std.mem.eql(u8, a.attack_name, @import("temple.zig").launcher_name)) {
        if (!@import("temple.zig").launch(world, index)) return;
    }
    if (a.getPtr(.carrier)) |cfg| if (@import("air/carrier.zig").limited(world, index, cfg.count)) return;
    if (a.get(.ward)) |ward| if (@import("abilities/ward.zig").limited(ward, world, w.owner)) return;
    if (a.get(.trap)) |trap| {
        if (@import("trap.zig").limited(trap, world, w.owner, &self.limited_until)) return;
        if (a.has(.supply) and a.get(.supply).?.point_only) w.mode = .TargetSelectedPoint;
    }
    // FilterIfAttackHasTarget.FilterBloon (f2fc80) reads the
    // result of the other attack's last FindTarget (10d6030).
    // A new range query here would change it during a reload.
    if (w.gate != model.none) {
        const gate = world.attack(w.gate);
        for (world.data.weapons[0..world.data.firing], 0..) |other, slot| {
            if (other.owner != w.owner or slot == index) continue;
            if (other.attack != w.gate and (gate.attack_name.len == 0 or
                !std.mem.eql(u8, world.attack(other.attack).attack_name, gate.attack_name))) continue;
            if (world.cycles[slot].had_valid_target) return;
            break;
        } else return;
    }
    var parent_rotation: ?f32 = null;
    var target = if (forced != null) forced else self.pending;
    var lost_during_windup = false;
    if (a.airborne) {
        if (world.data.aircraft[w.air].drone != null) target = world.aircraft[w.air].drone.aim orelse return;
        if (w.controller and world.aircraft[w.air].pilot != null)
            target = @import("air/air.zig").focus(&world.aircraft[w.air], world, w, a) orelse return;
        const air = world.aircraft[w.air];
        if (a.value(.over_track)) {
            for (world.data.centers) |center| {
                if (air.pos.sub(center).len2() < 25) break;
            } else return;
        }
        w.pos = air.pos;
        w.height = air.height;
        if (a.continuous) fixed = .{ .pos = air.pos, .rotation = air.angle, .height = air.height };
    }
    const pending_target = self.pending_target;
    self.pending = null;
    self.pending_target = .{};
    if (target) |t| {
        if (t.point) |p| {
            if (p.ally != 0 and mixture.find(world, p.ally) == null) target = null;
        } else {
            const i = world.indexOf(t.id);
            if (i == null and animation_done and forced == null) {
                lost_during_windup = true;
                const point = self.last_bloon_pos.add(t.offset);
                // Weapon.Emit (f40350) uses a fixed point only for the
                // ArcWeapon. BaseEmit (f2dd80) retains its full height.
                if (w.sky != null and a.has(.arrival) and self.last_point != null) {
                    var stored = self.last_point.?;
                    stored.rotation = self.heading;
                    target = .{ .point = stored };
                    lost_during_windup = false;
                } else target = .{ .point = .{ .pos = point, .rotation = self.heading } };
            } else if (i == null or world.bloons.items[i.?].invulnerable) target = null;
        }
    }
    var count: u32 = 0;
    if ((a.get(.submerged) orelse false) or (a.continuous and !a.airborne)) {
        target = .{ .point = .{ .pos = w.pos, .height = w.height, .rotation = 0 } };
    } else if (w.follow_cursor) {
        const p = world.data.pointer;
        // Target Focus replaces the aim point. RandomTargetSpread.Emit
        // (f3d0d0) still rotates the mortar marker by RotateToPointer (110b270).
        const rotation = if (fixed) |q| q.rotation else if (a.rotates) direction(world, w, p).rotation() else 0;
        target = .{ .point = .{ .pos = p, .height = world.data.terrain.elevation(p), .rotation = rotation } };
    } else if (fixed) |p| {
        if (!animation_done or w.mode != .TargetSelectedPoint) target = .{ .point = p };
    } else if (target == null and a.value(.trojan) != 0) {
        target = try bloon.randomTarget(world, w, a);
    } else if (target == null and a.has(.mixture)) {
        target = mixture.select(a.get(.mixture).?, world, w, a.reach);
    } else if (target == null and a.has(.deployment)) {
        if (w.sites.len == 0) return;
        self.next_site = if (self.next_site +| 1 < w.sites.len) self.next_site + 1 else 0;
        target = .{ .point = w.sites[self.next_site] };
    } else if (target == null and a.has(.supply) and a.get(.supply).?.enabled(w.mode)) {
        if (a.get(.supply).?.fallback) {
            // TargetTrackOrDefaultAcidPool.GetTargets.MoveNext (1136290)
            // yields a position, not a live target. Preserve the chosen
            // collision offset and strip only the layer's display height.
            if (bloon.select(world, w, a, null, null)) |selected| {
                const enemy = Target.resolve(world, selected) orelse return;
                const layer = world.data.layers[world.bloons.items[enemy.index.?].layer];
                const pos = enemy.pos.add(selected.offset);
                target = .{ .point = .{
                    .pos = pos,
                    .height = enemy.height - layer.heightOffset(),
                    .rotation = if (a.rotates) direction(world, w, pos).rotation() else 0,
                } };
            }
        }
        if (target == null) {
            const selected_point = if (control) |ptr| ptr.point else null;
            if (awaiting_points and selected_point == null) return;
            const spot = try @import("supply.zig").target(&self.dispenser, world, w, a, index, selected_point);
            if (spot) |p| {
                var aim = p;
                // RotateToTarget.ApplyRotation (110ce60) also consumes
                // position targets. The eject offset uses this heading.
                if (a.rotates) aim.rotation = direction(world, w, p.pos).rotation();
                target = .{ .point = aim };
            }
        }
    } else if (target == null and world.corvus != null and world.corvus.?.slot == index) {
        target = @import("heroes/corvus.zig").hauntTarget(&world.corvus.?, world, w, a);
    } else if (target == null and w.controller and index + 1 < world.data.firing and
        world.data.weapons[index + 1].owner == w.owner and
        std.mem.eql(u8, world.attack(world.data.weapons[index + 1].attack).attack_name, off_hand))
    {
        const off = &world.cycles[index + 1];
        target = handTargets(off, world, w, a);
        parent_rotation = off.heading;
    } else if (target == null and std.mem.eql(u8, a.attack_name, off_hand)) {
        if (self.signal) |signal| {
            if (signal.tick == world.tick) target = signal.aim;
        }
        parent_rotation = self.heading;
    } else if (target == null) {
        const count_visible = a.has(.rules) and a.get(.rules).?.factors.len > 0;
        target = if (a.value(.requires) != 0) alternate(self, world, w, a) else bloon.select(world, w, a, null, if (count_visible) &count else null);
    }
    if (a.has(.rules) and a.get(.rules).?.empty_clip) {
        // BurstWeaponIncreasingArcBehavior.Process (f91c90) can see
        // a newly shortened reload after Weapon.Process has run.
        // On the next tick the queued point replaces even a valid
        // target (f41f80), at the previous bearing and height 20.
        if (!animation_done and self.clip != 0 and self.ready < world.tick and self.last_point != null) {
            var point = self.last_point.?;
            // BurstWeaponIncreasingArcBehavior.Process (f91c90)
            // projects the tower to display space (1287fa0), raises
            // its aim, and extends the bearing to the attack range.
            if (w.sky != null) {
                var origin = w.pos;
                origin.y -= (a.get(.aim_height) orelse 10) / track.camera;
                point.rotation = self.heading;
                point.pos = origin.add(Vec.forward(point.rotation).scaled(a.reach));
            }
            point.height = 20;
            target = .{ .point = point };
        } else if (target) |t| {
            if (t.point == null) {
                const enemy = Target.resolve(world, t) orelse return;
                self.last_point = .{ .pos = enemy.pos, .rotation = direction(world, w, enemy.pos.add(t.offset)).rotation() };
            }
        }
    }
    if (!animation_done) self.had_valid_target = target != null;
    if (a.get(.rotate_air_unit)) |rotation| {
        // TargetFirstAirUnit.GetTarget (1114c00) supplies the center.
        // The other aircraft settings may select a collision circle.
        if (rotation.center) {
            if (target) |*t| t.offset = .{};
        }
        // Several weapon slots can share one attack and frame target.
        for (world.data.weapons[0..world.data.firing], 0..) |other, j| {
            if (w.air != other.air or !std.mem.eql(u8, world.attack(other.attack).attack_name, a.attack_name)) continue;
            world.cycles[j].tracked = if (target) |t| .{ .id = t.id, .offset = t.offset } else null;
            break;
        }
    } else if (a.value(.use_main_rotation) or @import("paragon.zig").tracks(a)) {
        self.tracked = if (target) |t| .{ .id = t.id, .offset = t.offset } else null;
    }
    const selected = target orelse {
        if (a.get(.ward)) |ward| self.ready = world.tick +| ward.retry;
        return;
    };
    var b = Target.resolve(world, selected) orelse return;
    if (a.has(.rotate_air_unit) and b.index != null)
        @import("air/air.zig").faceTarget(world, w, a, b.pos.add(selected.offset));
    if (self.sentry != model.none and a.rotates and b.index != null) parent_rotation = self.sentry_rotation;
    b.lost_during_windup = lost_during_windup;
    if (self.chassis) |base| {
        // RotateToTargetAttackOffset.SetRotation (110cba0) writes
        // the world bearing directly while ignoring parent rotation.
        if (!lost_during_windup and !a.has(.attack_origin)) parent_rotation = base.angle;
    } else if (!w.controller and a.rotates) {
        if (@import("abilities/casting.zig").primary(world.data.weapons, w.owner)) |main| {
            if (world.cycles[main].chassis) |base| parent_rotation = base.angle;
        }
    }
    if (parent_rotation) |base| {
        // RotateToTarget.ApplyRotation (110ce60) stores the local
        // angle first. UpdatePositionFromParent then adds the base.
        const heading = direction(world, w, b.pos.add(selected.offset)).rotation();
        b.rotation = base + (heading - base);
    }
    // Target.IsValid (d06b60) rejects a reused object with a new ID.
    // ArriveAtTarget.SetTarget (fad7e0) still subscribes to that live
    // object before testing validity. Destruction before first travel
    // can replace the invalid target with a fixed point (facb50).
    if (lost_during_windup) {
        b.retained = pending_target;
        // ProjectileModelMod (f294d0) reads the retained model even
        // if the target died during the firing animation.
        b.camo = self.pending_camo;
        if (a.has(.arrival)) {
            if (flight.live(pending_target, world)) |i| b.id = world.bloons.items[i].id;
        }
    }
    // BloonDistanceRateBonus.GetRate (f901e0) independently asks
    // for Close and measures Target.GetPosition, including offsets.
    // With no live Close target the distance bonus uses rangeMax,
    // even for a burst that overrides its next shot's position.
    var rate_point = b.pos;
    if (a.get(.rules)) |rules| for (rules.factors) |factor| {
        if (factor.kind != .distance) continue;
        var close = w;
        close.mode = .Close;
        if (bloon.select(world, close, a, null, null)) |aim| {
            if (Target.resolve(world, aim)) |nearest| rate_point = nearest.pos.add(aim.offset);
        } else rate_point = w.pos.add(.{ .x = factor.values[1] });
        break;
    };
    const rate = @import("timing.zig").adjust(&self.timing, world, w, a, rate_point, count, !animation_done);
    // Weapon.Process clears animationStartedAt and calls SpawnDart on
    // completion. Losing the original target cannot start a second windup.
    if (!animation_done) {
        // Weapon.Process (f41f80) stamps ordinary weapons with
        // roundTime.elapsed, which excludes idle menu ticks.
        self.last_emission = world.clock;
        self.ready = world.tick +| rate.period;
        self.last_period = if ((a.burst == 1 or w.momentum != model.none) and a.value(.random_rate) == 0 and
            (a.period == rate.period or dynamicReload(w, a))) rate.period else 0;
        if (a.value(.enables) != 0) self.signal = .{ .tick = world.tick, .aim = selected };
        if (a.animation > 0) return windup(self, world, w, selected, b, a.animation);
    }
    if (world.rabbit) |*rabbit| if (rabbit.slot == index) {
        rabbit.strike(world, b.pos, rate.period);
        w.pos = b.pos;
        w.height = b.height;
    };
    if (a.get(.trap)) |trap| if (trap.scatter != null) try @import("trap.zig").replace(world, w.owner);
    if (world.streak) |*s| if (s.id == w.owner) {
        s.fired(world.clock);
    };
    if (a.value(.mana_change) != 0 and world.magus != null) world.magus.?.fired(a.value(.mana_change));
    const fire_index = world.fires.items.len;
    // RandomRate.ProjectilesCreated (fb56c0) offsets the last emission.
    if (a.value(.random_rate) != 0) {
        const delay = world.rng.between(0, a.value(.random_rate));
        self.ready +|= delay;
        self.last_emission +|= delay;
    }
    // SpawnDart observes animationStartedAt after Process clears it.
    const owner = if (self.plane) |plane| plane.key else if (self.sentry != model.none) @import("sentry.zig").key(self.sentry) else @import("subtower.zig").Phoenix.weaponOwner(w, world.data.aircraft);
    try world.fires.append(world.alloc, .{ .companion = if (self.companion.born != null and (w.air != model.none or w.orbit != null or a.has(.trance))) index else model.none, .owner = owner, .attack = w.attack, .rate = rate.period, .offset = a.animation, .last = self.last_emission });
    if (w.ammo != 0) {
        self.spent_ammo += 1;
        if (self.spent_ammo >= w.ammo) world.rebind = true;
    }
    if (a.value(.pause_others) != 0) {
        for (world.data.weapons[world.data.early..world.data.firing], world.data.early..) |other, i| {
            if (other.owner != w.owner or i == index) continue;
            const c = &world.cycles[i];
            const wake = world.tick +| a.value(.pause_others) +| 1;
            if (wake > c.ready) c.last_period = 0;
            c.ready = @max(c.ready, wake);
            if (c.pending != null) c.due = @max(c.due, wake);
        }
    }
    const first_volley = self.volley;
    // CycleAnimation.GetAnimation (f97250) samples the synced stream
    // once per swing on Sauda's affliction weapon.
    if (a.has(.affliction)) _ = world.rng.next();
    // AlternateProjectile.GetAnimation (f8e240) advances the counter
    // once per throw. GetProjectile (f8e680) reads it for every pellet.
    const alternate_attack = if (a.value(.alternates).len != 0) self.timing.choose(a.value(.alternates)) else if (a.value(.alternate) != model.none and (first_volley + 1) % a.value(.swap_every) == 0) a.value(.alternate) else model.none;
    const burst_index = self.clip;
    self.clip = (self.clip + 1) % a.burst;
    if (self.clip != 0) {
        // BurstWeaponBehavior.ProjectilesCreated (f91740, f920c0)
        // backdates the clock at spawn, including the windup time.
        self.ready = world.tick +| a.interval;
        // The backdated emission still participates in a reload
        // when DamageBasedAttackSpeed replaces the rate mutator.
        if (w.momentum != model.none) self.last_period = rate.period;
        self.last_emission = @as(i64, world.clock) + a.interval - rate.period;
        world.fires.items[fire_index].last = self.last_emission;
    }
    var rotations: usize = 0;
    self.fraction += rate.missed;
    while (true) {
        if (a.value(.other) != model.none) {
            const j = world.data.aircraft[w.air].jet orelse return error.MissingController;
            const primary = @intFromBool(j.alternate);
            try jetVolley(self, world, w, index, a, b, selected.offset, primary);
            if (j.boost) try jetVolley(self, world, w, index, a, b, selected.offset, primary ^ 1);
            self.volley +%= 1;
            if (self.fraction <= 1) break;
            self.fraction -= 1;
            continue;
        }
        var selected_weapon = w;
        if (alternate_attack != model.none) selected_weapon.attack = alternate_attack;
        selected_weapon.attack = @import("timing.zig").select(&self.timing, world, selected_weapon.attack, self.volley != first_volley);
        const payload = world.attack(selected_weapon.attack);
        if (payload.get(.delayed)) |burst| {
            const wait = burstDelay(self, a.value(.alternates), alternate_attack, burst[2]);
            var pending = @import("air/air.zig").Burst{
                .due = @max(burst[1], world.tick +| wait),
                .remaining = burst[0],
                .interval = burst[1],
                .attack = selected_weapon.attack,
            };
            if (w.air == model.none) {
                const origin = launch(world, selected_weapon, index, payload, b, selected.offset, self.volley, 0, .{});
                pending.ground = .{ .pos = origin.pos, .dir = origin.dir, .height = origin.height, .target = b.id, .offset = selected.offset };
            }
            // EmissionOverTime.Emit (f2a680) resets lastEmit to
            // zero. Process (f2a9f0) can run on this same tick.
            try @import("air/air.zig").advanceBurst(&pending, world, index, w.air);
            self.delayed = if (pending.remaining == 0) null else pending;
            self.volley +%= 1;
            return;
        }
        const angles = payload.value(.burst_angles);
        const burst_angle = if (angles.len > burst_index) angles[burst_index] else null;
        if (peels) |remaining| remaining.* -|= w.peels;
        const rolls = try world.rolls(payload, burst_angle);
        if (payload.value(.multi_instant) != 0) {
            // MultiInstantEmission takes one target list at emission time.
            var used: [128]u32 = undefined;
            var aim = selected;
            for (0..payload.value(.multi_instant)) |i| {
                if (i != 0) aim = bloon.selectRemaining(world, w, payload, null, null, used[0..i], false) orelse break;
                const victim = Target.resolve(world, aim) orelse break;
                used[i] = victim.id;
                var child = emit(world, selected_weapon, index, payload, victim, aim.offset, self.volley, 0, .{ .burst_angle = burst_angle });
                child.pierce = self.timing.emittedPierce(child.pierce);
                try world.addShot(child);
            }
            self.volley += 1;
            break;
        }
        // EmissionWithOffsets.Emit (f2d230) only advances the
        // marker for the primary volley. A fractional double shot
        // uses the same marker, including on the following cycle.
        const same_marker = payload.value(.markers).len > 0 and !payload.has(.dispersion) and !payload.value(.closest_marker);
        const marker_volley = if (same_marker) first_volley else self.volley;
        const random_angle = payload.value(.random_angle);
        for (0..payload.count) |i| {
            const roll = if (rolls.len > 0) rolls[i] else emission.Roll{};
            // A double shot does not advance the marker counter (f2d230).
            const marker = if (payload.value(.spread_markers) and self.volley != first_volley) payload.count - 1 else i;
            var shot = emit(world, selected_weapon, index, payload, b, selected.offset, marker_volley, @intCast(marker), roll);
            shot.sentry = self.sentry;
            for (payload.triggers) |rule| if (rule.kind == .scatter_exhaust) {
                shot.scatter = try @import("supply.zig").scatterTargets(world, rule.track_range);
                break;
            };
            if (w.sky != null) try @import("sky.zig").modify(world, index, &shot);
            if (payload.value(.random_rotation)) rotations += 1;
            // Spin.ProjectilesCreated (fb8050) rotates the emitted direction.
            if (spin != 0) shot.dir = shot.dir.rotated(self.spin);
            if (random_angle != 0) shot.dir = shot.dir.rotated(world.rng.single() * random_angle - random_angle * 0.5);
            shot.pierce = self.timing.emittedPierce(shot.pierce);
            if (payload.get(.rules)) |rules| if (rules.life_pierce) |life| {
                shot.pierce += self.timing.extra(life, world.lives, shot.pierce);
            };
            if (payload.get(.line)) |line| {
                // LineProjectileEmission.Emit (f35860) uses the
                // direction from the eject point for a targeted line
                // without a separate display rotation.
                const end = b.pos.add(selected.offset);
                if (b.index != null and !line.tower_rotation and line.from_target == 0) {
                    const ray = end.sub(shot.pos);
                    if (ray.len2() > 0) shot.dir = Vec.forward(ray.rotation());
                }
                try @import("../combat/line.zig").emit(&self.beam, world, line, &shot, selected_weapon.pos, end);
                // The line resolves immediately and disables further
                // collisions. The projectile remains until Age expires.
                if (shot.pierce > 0) try world.addShot(shot);
                try world.flush();
            } else if (payload.instant) {
                // InstantDamageEmission.Emit (f33870) uses Target.GetPosition
                // (d063e0), including the visible collision circle on a blimp.
                // Process (f33bc0) collides only if the target still has a bloon.
                shot.factory_slot = try world.shot_factory.instant(world.alloc, world.shots.items);
                shot.pos = b.pos.add(selected.offset);
                shot.height = b.height;
                // SpawnDart (f42d40) emits the entire fractional volley
                // before InstantDamageEmission.Process (f33bc0). Each
                // Emit (f33870) overwrites the single pending projectile.
                // Earlier projectiles remain in the collision factory.
                if (lost_during_windup and payload.only_target and !payload.at_target) {
                    shot.height = pending_target.last_z;
                    shot.ttl = model.none;
                    try world.addShot(shot);
                    continue;
                }
                if (self.fraction > 1) {
                    try world.addShot(shot);
                    continue;
                }
                if (b.index) |victim| if (world.bloons.items[victim].hp != 0) {
                    if (payload.get(.vine)) |age| {
                        const layer = world.data.layers[world.bloons.items[victim].layer];
                        const duration = (@sqrt(layer.leak) + 1 + layer.vine_bonus) * 0.125;
                        self.ready = @max(self.ready, world.tick +| age +| @as(u32, @intFromFloat(duration * 60)));
                    }
                    try damage.strike(world, &shot, victim);
                };
                if (shot.pierce > 0 and payload.at_target and payload.only_target and !payload.has(.bounce) and b.index != null) {
                    // InstantDamageEmission.Process (f33bc0) delivers
                    // one collision. Instant.Process (fe79d0) follows a
                    // surviving target with the original circle offset.
                    try world.addShot(shot);
                } else if (shot.pierce > 0 and shot.motion.bounce_due != null) {
                    // The collision callback runs at birth. The first
                    // RetargetOnContact.Process turn is next tick.
                    if (!payload.at_target) shot.elapsed = 1;
                    try world.addShot(shot);
                } else if (payload.triggers.len != 0) {
                    // JungleVineEffect.Collide (fe8250) starts the limiter
                    // and retains the entity until its ageing behavior fires.
                    if (payload.has(.vine)) try world.addShot(shot);
                    // Instant collisions bypass Shot.advance, but still
                    // exhaust the projectile (fc9cd0). This can spawn
                    // a persistent area at the impact position.
                    if (shot.pierce != 0) try projectile.trigger(&shot, world, .expire, null, false);
                    try projectile.trigger(&shot, world, .exhaust, null, false);
                }
                // InstantDamageEmission.Process (f33bc0) on the cast
                // turn leaves triggered children in the creation queue.
                const on_cast = w.activation != null and w.activation.?.start == world.clock;
                if (!on_cast or payload.triggers.len == 0) try world.flush();
            } else {
                try world.addShot(shot);
            }
            if (payload.get(.rules)) |rules| if (rules.heat) |heat| {
                if (self.timing.heat >= heat.threshold and b.index != null) {
                    const victim = &world.bloons.items[b.index.?];
                    if (victim.hp > 0) {
                        try @import("../bloons/status.zig").attach(world, victim, heat.burn, index, 0);
                        const area = projectile.Emission{
                            .weapon = index,
                            .attack = heat.area,
                            // TheBlazingSun.ProjectilesCreated (fbb670)
                            // passes the complete target position.
                            .pos = b.pos.add(selected.offset),
                            .height = b.height,
                            // AddRange copies the new projectile's hit list.
                            // A selected target has not necessarily been hit.
                            .previous = shot.hits.items,
                        };
                        try area.release(world);
                    }
                }
            };
            if (payload.value(.paired) != model.none) {
                if (w.scrapper != model.none) world.scrappers[w.scrapper].direction = shot.dir;
                var secondary = w;
                secondary.attack = payload.value(.paired);
                try world.addShot(emit(world, secondary, index, world.attack(payload.value(.paired)), b, selected.offset, self.volley, @intCast(i), .{}));
            }
        }
        if (w.fragments.len > 0) try @import("frost.zig").create(&w.fragments[0], world, index);
        if (a.get(.bonus_projectile)) |q| try @import("abilities/heat.zig").volley(&self.bonus, world, index, q);
        // RandomTargetSpread.Emit (f3d0d0) advances its marker only
        // once per frame. Extra emissions use the next marker.
        if ((!same_marker and !payload.has(.dispersion) and a.value(.alternate) == model.none) or self.volley == first_volley) self.volley += 1;
        if (self.fraction <= 1) break;
        self.fraction -= 1;
    }
    // SpawnDart (f42d40) dispatches ProjectilesCreated once after
    // all extra emissions from the fractional rate accumulator.
    // AgeRandom.Initialise (fabac0) rolls every lifespan before
    // RandomRotationWeaponBehavior.ProjectilesCreated (fb5840).
    for (0..rotations) |_| _ = world.rng.next();
    if (coating) |state| {
        const previous_level = state.level;
        state.use();
        // UseBerserkerBrew (10072e0) removes the mutator on the
        // last charge. SpawnDart's postfix observes that new rate,
        // although this emission already selected its payload.
        if (rate.period == a.period and previous_level != state.level)
            world.fires.items[fire_index].rate = world.attack(w.variants.?[state.mask()]).period;
    }
}

test "a new rate keeps the last emission but cannot infer an explicit deadline" {
    var cycle = Cycle{ .ready = 150, .last_period = 50, .volley = 0 };
    try std.testing.expectEqual(@as(u32, 125), cycle.readyAtRate(25));
    try std.testing.expectEqual(@as(u32, 180), cycle.readyAtRate(80));
    cycle.last_period = 0;
    try std.testing.expectEqual(@as(u32, 150), cycle.readyAtRate(25));
}

const Launch = struct { pos: Vec, dir: Vec, height: f32 };

pub fn ejectOffset(dir: Vec, eject: [3]f32) Vec {
    return .{ .x = dir.x * eject[1] + dir.y * eject[0], .y = dir.y * eject[1] - dir.x * eject[0] - eject[2] / track.camera };
}

fn onMap(pos: Vec) bool {
    return @abs(pos.x) <= 150 and @abs(pos.y) <= 116;
}

// Spawner.Emit (12b2220) only registers wave spawns, never split siblings.
pub fn onSpawn(world: *World, b: *const bloon.Bloon) !void {
    if (onMap(b.pos)) return preemptive(world, b);
    try world.process_list.outside_track.append(world.alloc, b.id);
}

// Spawner.Process (12b3e60) checks centers in spawn order before Bloon.Process.
// Entry is consumed even if the launcher is still forming or muted.
pub fn trackEntries(world: *World) !void {
    const pending = &world.process_list.outside_track;
    var kept: usize = 0;
    for (pending.items) |id| {
        const b = &world.bloons.items[world.indexOf(id) orelse continue];
        if (onMap(b.pos)) {
            try preemptive(world, b);
        } else {
            pending.items[kept] = id;
            kept += 1;
        }
    }
    pending.items.len = kept;
}

// PreEmptiveStrikeLauncher.OnBloonEnterTrack (10ab230) and Launch (10aad50).
fn preemptive(world: *World, b: *const bloon.Bloon) !void {
    if (b.invulnerable) return;
    for (world.data.weapons[0..world.data.firing], 0..) |slot, i| {
        if (slot.preemptive == model.none or slot.muted_until > world.clock or world.tick < slot.not_before) continue;
        if (world.boss.actors.items.len != 0 and world.boss.stunned(slot.owner, world.clock)) continue;
        if (world.strike) |c| if (c.owner == slot.owner) continue;
        if (!slot.preemptive_all and !world.data.layers[b.layer].moab) continue;
        const a = world.attack(slot.preemptive);
        const cycle = &world.cycles[i];
        // PCAT 117 stores the payload but omits the launcher throw offsets.
        const eject: [3]f32 = if (slot.preemptive_all)
            .{ if (cycle.preemptive_right) 8.5 else -8.5, 12, 37 }
        else
            .{ 0, -6, 11.2 };
        const pos = slot.pos.add(ejectOffset(Vec.forward(cycle.heading), eject));
        cycle.preemptive_right = !cycle.preemptive_right;
        try world.addShot(.{
            .id = world.next_shot,
            .weapon = @intCast(i),
            .attack = slot.preemptive,
            .pos = pos,
            .origin = pos,
            .height = slot.height + eject[2],
            .dir = .{ .y = 1 },
            .ttl = a.duration(&world.rng),
            .pierce = a.pierce,
            .step = a.step,
            .radius = a.radius,
            .target = b.id,
            .motion = .{ .emission_target = flight.capture(b, world) },
        });
        world.next_shot += 1;
    }
}

fn aimsFromEject(a: *const model.Attack) bool {
    return a.flags.aim_at_bloon and !a.rotates and a.has(.post_bearing);
}

// AlternateProjectile.GetEmission (f8e2f0) creates each alternate
// lazily. The new Process delegate (f2a9f0) joins on the next tick.
fn burstDelay(self: *Cycle, alternates: []const @import("timing.zig").Alternate, selected: u32, delay: u32) u32 {
    for (alternates, 0..) |alt, i| {
        if (alt.attack != selected) continue;
        const bit = @as(u4, 1) << @as(u2, @intCast(i));
        if (self.initialized_emissions & bit != 0) return 0;
        self.initialized_emissions |= bit;
        return @max(1, delay);
    }
    return delay;
}

test "each alternate burst waits for its own first process delegate" {
    const options = [_]@import("timing.zig").Alternate{
        .{ .interval = 2, .priority = 1, .attack = 8 },
        .{ .interval = 3, .priority = 2, .attack = 9 },
    };
    var cycle = Cycle{ .ready = 0, .volley = 0 };
    try std.testing.expectEqual(1, burstDelay(&cycle, &options, 8, 0));
    try std.testing.expectEqual(0, burstDelay(&cycle, &options, 8, 0));
    try std.testing.expectEqual(3, burstDelay(&cycle, &options, 9, 3));
    try std.testing.expectEqual(0, burstDelay(&cycle, &options, 9, 3));
    try std.testing.expectEqual(2, burstDelay(&cycle, &options, model.none, 2));
}

// AdoraEmission.GetDirection (f26360) finishes the centered offset
// before adding the tower bearing, rounding each operation in f32.
fn adoraBearing(facing: f32, step: f32, count: u32, index: u32) f32 {
    const half = @as(f32, @floatFromInt(count - 1)) * (step * 0.5);
    return (@as(f32, @floatFromInt(index)) * step - half) + facing;
}

test "Adora centers the fan before adding a fractional bearing" {
    try std.testing.expectEqual(@as(f32, 23.876549), adoraBearing(-81.12345, 30, 8, 7));
    try std.testing.expectEqual(@as(f32, -81.12345), adoraBearing(-81.12345, 30, 1, 0));
}

fn launch(world: *World, w: model.Weapon, slot: u32, a: *const model.Attack, b: Target, offset: Vec, volley: u32, i: u32, roll: emission.Roll) Launch {
    const point = b.pos.add(offset);
    var delta = direction(world, w, point);
    if (delta.x == 0 and delta.y == 0) delta.x = 1;
    // GetEjectPosition (f40cb0) uses the display rotation. Rotating
    // attacks on the same ground tower share that transform. A later
    // attack without RotateToTarget can still have a local eject offset.
    const toward = aimsFromEject(a);
    const deployed = slot < world.data.firing and world.attack(world.data.weapons[slot].attack).has(.deployment) and world.data.weapons[slot].attack != w.attack;
    const display = if (!deployed and !a.airborne and (b.index != null or toward))
        @import("abilities/casting.zig").primary(world.data.weapons, w.owner)
    else
        null;
    const previous = if (!w.controller and display != null) world.cycles[display.?].heading else 0;
    var rotation: f32 = if (toward) previous else b.rotation orelse if (a.rotates or !world.cached) delta.rotation() else previous;
    // RotateToTargetAttackOffset.Process (110ca30) restores independent
    // mounts to their initial radial direction (110ca90). SetRotation
    // (110cba0) subtracts the origin again after the vector addition.
    if (a.get(.attack_origin)) |q| if (q.independent and b.lost_during_windup and a.instantWrapper() != null) {
        const radial = Vec{ .x = q.offset[0], .y = q.offset[1] };
        // PCAT 117 retains the eight arm offsets but omits startRotation.
        // The arms start halfway between adjacent 45-degree axes.
        const start = @round((radial.rotation() - 22.5) / 45) * 45 + 22.5;
        const pivot = direction(world, w, .{}).scaled(-1);
        rotation = pivot.add(Vec.forward(start)).sub(pivot).rotation();
    };
    if (w.orbit != null and a.value(.magus) == .phoenix) {
        rotation = world.cycles[slot].orbit.rotation() + 90;
    }
    if (a.value(.use_main_rotation) and display != null) {
        const main = &world.cycles[display.?];
        // RotateToTarget.Process (110d630) lets a throwing main weapon
        // turn the shared transform. Between throws it retains the last
        // secondary aim until this emission updates the tower.
        const primary = world.attack(world.data.weapons[display.?].attack);
        rotation = if (main.pending != null or !primary.value(.rotate_during_throw)) previous else world.cycles[slot].heading;
        world.cycles[slot].heading = delta.rotation();
        if (w.scrapper != model.none) world.scrappers[w.scrapper].direction = Vec.forward(delta.rotation());
    }
    const markers = a.value(.markers);
    const closest_marker = a.value(.closest_marker);
    const fighter = a.airborne and world.cycles[slot].plane != null;
    // FireFromAirUnit.EmitRotation (f9caf0) sets the aircraft heading
    // before EmissionWithOffsets (f2d230) or ParallelEmission (f3a170)
    // rotates the eject position and the projectile direction.
    if (a.airborne and (world.data.aircraft[w.air].reinforcement or a.has(.rotate_air_unit) or a.has(.parallel) or a.flags.aim_at_bloon or fighter or (w.controller and world.aircraft[w.air].pilot != null) or
        (markers.len != 0 and !closest_marker))) rotation = world.aircraft[w.air].angle;
    // RotateToTarget.ApplyRotation (110ce60) adds additionalRotation
    // in degrees. GetEjectPosition (f40cb0) rotates by that stored angle
    // once. Composing two unit vectors rounds the ejection point twice.
    if (std.mem.indexOf(u8, a.attack_name, "BladeShooter") != null) rotation = 0;
    if (a.continuous and std.mem.eql(u8, a.weapon_name, "WeaponModel_SabotageWeapon")) if (@import("abilities/casting.zig").primary(world.data.weapons, w.owner)) |main| {
        rotation = world.cycles[main].heading;
    };
    const mounted = rotation + a.mount;
    var dir = Vec.forward(mounted);
    if (a.has(.attack_origin) or (display != null and world.cycles[display.?].chassis != null)) {
        world.cycles[slot].heading = rotation;
    } else if (a.rotates and display != null) {
        world.cycles[display.?].heading = rotation;
    } else if (w.controller and slot < world.cycles.len and b.index != null and !a.flags.aim_at_bloon) {
        world.cycles[slot].heading = delta.rotation();
    }
    const marker = if (a.value(.spread_markers)) i else volley;
    var eject = if (markers.len == 0) a.eject else markers[marker % markers.len];
    if (closest_marker) {
        // EmissionClosestOffset.Emit (f29820) rotates each marker by
        // the source heading, then minimizes planar target distance.
        rotation = if (@import("abilities/casting.zig").primary(world.data.weapons, w.owner)) |main|
            if (world.cycles[main].chassis) |base| base.angle else world.cycles[main].heading
        else
            0;
        dir = Vec.forward(rotation);
        var nearest = std.math.inf(f32);
        for (markers) |m| {
            const local = Vec{ .x = m[0], .y = m[1] };
            const d = w.pos.add(local.rotated(rotation)).sub(point).len2();
            if (d < nearest) {
                nearest = d;
                eject = m;
            }
        }
    }
    // PathMovementFromScreenCenter rotates the flying tower itself.
    // GetEjectPosition (f40cb0) uses that rotation before aiming the
    // emitted projectile from the resulting position.
    const circular = a.airborne and world.data.aircraft[w.air].circle != null;
    const fixed_display = w.grave != model.none and world.data.graves[w.grave].prince;
    const companion_plane = a.airborne and world.data.aircraft[w.air].plane != null and world.cycles[slot].companion.born != null;
    // EmissionClosestOffset.Emit (f29820) adds the rotated XYZ marker
    // directly, without projecting its height onto the camera plane.
    const side = if (closest_marker) (Vec{ .x = eject[0], .y = eject[1] }).rotated(rotation) else ejectOffset(if (fixed_display) .{ .y = 1 } else if (circular or companion_plane) Vec.forward(world.aircraft[w.air].angle) else dir, eject);
    // RandomTargetSpread.Emit (f3d0d0) passes its rotated marker to
    // BaseEmit directly. Without markers it uses the world eject point.
    const origin = if (a.get(.attack_origin)) |q| (if (q.eject) localOrigin(world, w, a) else w.pos) else w.pos;
    var pos = if (a.has(.dispersion) and markers.len != 0) side else origin.add(side);
    // LineProjectileEmission.Emit (f35860) obtains the unprojected
    // marker first, then AdjustHeightInCameraSpace (1287070) projects
    // the world position. Projecting the marker rounds differently.
    if (a.has(.line) and eject[2] != 0) {
        pos = origin.add((Vec{ .x = eject[0], .y = eject[1] }).rotated(mounted));
        pos.y -= eject[2] / track.camera;
    }
    if (circular and b.index != null and !a.flags.arc_emission)
        dir = Vec.forward(point.sub(pos).rotation());
    if (a.mount != 0 or a.bearing != 0) {
        rotation = mounted + a.bearing;
        dir = Vec.forward(rotation);
    }
    if (a.get(.parallel)) |spread| {
        // EmissionRotationOffDisplayOnEmit (f2bb40) applies the bearing
        // after ParallelEmission (f3a170) has positioned the pair.
        const axis = if (a.value(.display_on_emit)) Vec{ .y = 1 } else dir;
        pos = pos.add(emission.parallelOffset(axis, spread, a.count, i));
    }
    const air_arc = a.flags.arc_emission and a.airborne;
    if (a.has(.spread) or a.count > 1 or a.rotation_offset != 0 or a.offset != 0 or (air_arc and a.flags.use_air_rotation)) {
        // ArcEmission.GetDirection (f27180) starts from the attack's
        // transform, independently of FireFromAirUnit's eject transform.
        const facing = if (air_arc and companion_plane) point.sub(w.pos).rotation() else if (air_arc and (circular or a.flags.use_air_rotation)) world.aircraft[w.air].angle else if (air_arc and (a.continuous or fighter)) a.mount + a.bearing else rotation;
        dir = if (!a.flags.arc_emission and a.arc_step != 0 and a.has(.seek) and a.get(.seek).?.pursuit != null)
            Vec.forward(adoraBearing(facing, a.arc_step, a.count, i))
        else
            emission.direction(a, roll, facing, i);
        pos = pos.add(roll.pos);
    }
    if (fighter and !air_arc and markers.len == 0 and !a.flags.use_air_rotation)
        dir = Vec.forward(a.mount + a.bearing);
    // EmissionWithOffsets (f2d230) uses the direct target vector for
    // the projectile while the marker follows the aircraft transform.
    if ((a.has(.rotate_air_unit) or fighter) and markers.len != 0 and b.index != null) dir = normalized(point.sub(w.pos));
    // UseParentEject.EmitPosition (fbcd80) samples the display, even
    // after the target dies. SingleEmmisionTowardsTarget.GetDirection
    // (f3ea50) rotates the vector from that point before normalizing.
    if (a.flags.aim_at_bloon and a.has(.post_bearing)) {
        dir = normalized(point.sub(pos).rotated(a.value(.post_bearing)));
    } else {
        // EmissionRotationOffBloonDirection (f2b5d0) uses the live center.
        // EmissionArcRotationOffTowerDirection (f27ce0) follows arc spread.
        if (a.flags.aim_at_bloon and b.index != null) dir = Vec.forward(b.pos.sub(pos).rotation());
        if (a.get(.post_bearing)) |angle| dir = Vec.forward(dir.rotation() + angle);
    }
    const cone = a.value(.rotation_cone);
    if (cone > 0) {
        const delta_angle = @as(f32, @floatCast(world.rng.double() * cone)) - cone * 0.5;
        dir = dir.rotated(delta_angle);
    }
    return .{ .pos = pos, .dir = dir, .height = w.height + eject[2] };
}

// ProjectileModelMod (f294d0) builds the clone on the first camo
// target, returning the original model until the next camo emission.
fn useCamoClone(cached: *bool) bool {
    defer cached.* = true;
    return cached.*;
}

test "the first camo projectile prepares the clone used on subsequent shots" {
    var cached = false;
    try std.testing.expect(!useCamoClone(&cached));
    try std.testing.expect(useCamoClone(&cached));
}

fn emit(world: *World, w: model.Weapon, slot: u32, a: *const model.Attack, b: Target, offset: Vec, volley: u32, i: u32, roll: emission.Roll) Shot {
    const start = launch(world, w, slot, a, b, offset, volley, i, roll);
    const point = b.pos.add(offset);
    var pos = start.pos;
    var ttl = a.duration(&world.rng);
    // Build 27219645, Age.Process (fac0c0). PCAT 117 carries the
    // fireball's TravelStrait lifetime but omits its shorter Age timer.
    if (a.absolute_age and a.has(.seek) and std.mem.eql(u8, a.projectile_name, "ProjectileModel_FireballProjectile"))
        ttl = @min(ttl, 20 * 60);
    // Aircraft spawned inside Etienne's auras extend TravelStrait
    // (101c890). The launch tick counts toward total flight.
    if (a.airborne and world.aircraft[w.air].drone.range_scale != 1) {
        const duration: f32 = @floatFromInt(ttl + 1);
        ttl = @as(u32, @intFromFloat(duration * world.aircraft[w.air].drone.range_scale)) - 1;
    }
    const dir = if (a.value(.zero_rotation)) Vec{ .y = 1 } else start.dir;
    // Emission.BaseEmit (f2dd80) raises the eject point to the target's
    // underlying surface. On a split, the position can still carry the
    // previous layer's elevation while the model already describes a child.
    const elevation = if (b.index) |j| world.data.layers[world.bloons.items[j].layer].heightOffset() else 0;
    // A fireWithoutTarget volley uses a synthetic point for direction
    // only. Target.GetPosition fails, so BaseEmit skips the Z clamp.
    const surface = if (b.retained.id != 0) flight.surface(b.retained, world) else b.height - elevation;
    var height = if (a.continuous and b.index == null) start.height else @max(start.height, surface);
    var aim = point;
    var end_height = b.height;
    if (a.get(.dispersion)) |spread| {
        // RandomTargetSpread.Emit retargets the projectile after BaseEmit.
        // ArriveAtTarget keeps the original eject position for its arc.
        aim = point.add(Vec.randomOffset(&world.rng, spread));
        end_height = world.data.terrain.elevation(aim);
    } else if (a.at_target and !a.has(.arrival) and !a.has(.supply) and (!a.only_target or a.instant)) {
        if (a.instantWrapper()) |instant| {
            // Direct hits start on the targeted circle. A fixed Instant
            // instead moves from the eject point on its first process turn.
            if (!instant.fixed and !a.has(.deployment)) {
                pos = point;
                if (!instant.ignore_z) height = b.height;
            }
        } else {
            pos = b.pos;
            height = b.height;
        }
    }
    const id = world.next_shot;
    world.next_shot += 1;
    var shot = Shot{
        .id = id,
        .straight = world.map_actor == null and b.ally == 0 and projectile.straightFlight(a),
        .weapon = slot,
        .attack = w.attack,
        .pos = pos,
        .origin = pos,
        .step = a.step * roll.speed,
        .radius = a.radius,
        .dir = dir,
        .ttl = ttl,
        .pierce = a.pierce,
        .height = height,
        .target = b.id,
        .motion = .{ .offset = offset, .turn_sign = roll.turn, .ally = b.ally },
        .inherit_camo = a.inherit_camo and b.camo and useCamoClone(&world.cycles[slot].camo_clone),
    };
    if (a.triggers.len > 0) {
        const ref: EmissionTarget = if (b.index) |idx| flight.capture(&world.bloons.items[idx], world) else b.retained;
        shot.retainTarget(a, ref);
    }
    // TravelAlongPath.SetTarget (101bb00) snapshots the actual target's
    // path and progress, which can differ from the tower's nearest point.
    if (a.get(.carry)) |q| if (b.index) |target_index| {
        const victim = world.bloons.items[target_index];
        shot.motion.rail = .{ .path = victim.path, .distance = victim.distance, .offset = .{}, .dz = 0, .reverse = q.reverse };
    };
    if (a.get(.frost_tracking)) |q| {
        shot.step = q.minimum;
        if (a.get(.emitters)) |mask| if (@import("frost.zig").origin(world, w.pos, b.pos, mask)) |provider| {
            shot.pos = provider.pos;
            shot.origin = provider.pos;
            shot.height = provider.height;
        };
    }
    if (a.value(.pool_every) != 0) shot.motion.force_pool = (volley + 1) % a.value(.pool_every) == 0;
    if (a.has(.curvy) and roll.turn == 0) shot.motion.turn_sign = if (world.rng.next() & 1 == 0) 1 else -1;
    if (a.get(.rules)) |rules| if (rules.crit_roll) |crit| {
        const distance = model.roundEven(@sqrt(w.pos.sub(point).len2()));
        shot.motion.crit_chance = crit[0] + distance * crit[1];
    };
    if ((a.has(.dispersion) or (a.at_target and a.has(.supply))) and !a.has(.arrival)) {
        shot.motion.end = if (a.has(.dispersion)) aim else b.pos;
        shot.motion.end_z = if (a.has(.dispersion)) end_height else b.height;
    }
    if (a.instantWrapper()) |instant| {
        // Instant.Process (fe79d0) checks the original Target's validity
        // on its first turn, including loss during the windup.
        if (b.lost_during_windup and instant.expire) shot.target = b.retained.id;
        shot.motion.start_z = b.height;
        shot.motion.end = point;
        shot.motion.end_z = b.height;
    }
    if (a.get(.arrival)) |arrival| {
        flight.initialize(arrival, &shot, aim, end_height);
        // SetTarget (fad7e0) zeros the duration for an invalid initial
        // target. Process (face00) skips its position write and expires
        // at the eject point. The display still sets the eject heading.
        if (b.lost_during_windup and !a.has(.dispersion)) {
            shot.motion.end = pos;
            shot.motion.end_z = height;
            shot.motion.duration = 0;
        }
    }
    // CreateTower.Exhausted (fd4f30) copies the projectile rotation.
    // BaseEmit (f2dd80) computes that angle from the emitted direction.
    if (a.value(.sentries).len != 0) shot.motion.deployment_rotation = dir.rotation();
    if (a.value(.sentries).len == 4) shot.motion.choice = @import("sentry.zig").expert(world);
    return shot;
}
