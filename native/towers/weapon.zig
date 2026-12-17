//! Attack targeting, throw windups and Weapon.SpawnDart cadence.
const std = @import("std");
const track = @import("../core/track.zig");
const model = @import("../catalog/model.zig");
const bloon = @import("../bloons/bloon.zig");
const emission = @import("../combat/emission.zig");
const damage = @import("../combat/damage.zig");
const Shot = @import("../combat/projectile.zig").Shot;
const EmissionTarget = @import("../combat/flight.zig").EmissionTarget;
const World = @import("../sim/world.zig").World;
const mixture = @import("mixture.zig");
const Vec = track.Vec;

pub const Signal = struct { tick: u32, aim: bloon.Aim };
pub const Fire = struct { owner: i64 = 0, attack: u32 = model.none, rate: u32, offset: i32, last: i64, started: i32 = -1 };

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
        return .{ .id = b.id, .pos = b.pos, .index = i, .camo = world.data.layers[b.layer].camo, .height = b.height(world) };
    }
};

fn direction(world: *const World, w: model.Weapon, point: Vec) Vec {
    const origin = Vec{ .x = w.pos.x, .y = if (world.cached) w.pos.y - 10 / track.camera else w.pos.y };
    return point.sub(origin);
}

pub const Cycle = struct {
    sentry: u32 = model.none,
    sentry_rotation: f32 = 0,
    child_spawn: ?struct { bloon: u32, shot: u32 } = null,
    shove_due: u32 = 0,
    bonus: @import("abilities/heat.zig").Counter = .{},
    orbit: Vec = .{ .y = 1 },
    blades: @import("orbit.zig").State = .{},
    spent_ammo: u32 = 0,
    zap: @import("sky.zig").Chain = .{},
    pierce_until: u32 = 0,
    jet_count: [2]u32 = .{ 0, 0 },
    winter_count: u32 = 0,
    winter_tier: f32 = 0,
    winter_in_zone: u32 = 0,
    winter_until: [8]u32 = @splat(0),
    bird: ?@import("falcon.zig").State = null,
    drag: ?@import("shark.zig").Drag = null,
    limited_until: u32 = 0,
    next_site: u32 = 0,
    heading: f32 = 0,
    spin: f32 = 0,
    psi_ready: u32 = 0,
    ready: u32,
    last_emission: i64 = 0,
    last_period: u32 = 0,
    initialized: bool = false,
    volley: u32,
    fraction: f32 = 0,
    clip: u32 = 0,
    pending: ?bloon.Aim = null,
    pending_target: EmissionTarget = .{},
    last_bloon_pos: Vec = .{},
    due: u32 = 0,
    damage: u64 = 0,
    pops: u64 = 0,
    earned: f64 = 0,
    timing: @import("timing.zig").State = .{},
    dispenser: @import("supply.zig").State = .{},
    supply_mask: u8 = 0,
    beam: @import("../combat/line.zig").State = .{},
    last_point: ?bloon.Point = null,
    signal: ?Signal = null,
    delayed: ?@import("air/air.zig").Burst = null,
    checked: ?u32 = null,
    visible: bool = false,
    had_valid_target: bool = false,

    fn alternate(self: *Cycle, world: *World, w: model.Weapon, a: *const model.Attack) ?bloon.Aim {
        for (world.data.weapons[0..world.data.firing], 0..) |*other, i| {
            if (other.owner != w.owner or world.attack(other.attack).enables != a.requires) continue;
            const primary = &world.cycles[i];
            const signal = primary.signal orelse continue;
            if (world.tick > signal.tick + 1) continue;
            if (a.view > 0) {
                if (self.checked == null or world.tick - self.checked.? > a.view_refresh) {
                    const b = Target.resolve(world, signal.aim) orelse return null;
                    const dir = direction(world, w, b.pos.add(signal.aim.offset)).rotated(a.mount + a.view_offset);
                    self.visible = bloon.select(world, w, a, .{ .dir = dir, .half = a.view * 0.5 }, null) != null;
                    self.checked = world.tick;
                    // FilterTargetAngleFilter copies both the time and the result
                    // to sibling filters with shareFilterTargets enabled.
                    for (world.data.weapons[0..world.data.firing], 0..) |*sibling, j| {
                        if (sibling.owner == w.owner and world.attack(sibling.attack).view > 0) {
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
        if (side == 1) w.attack = base.other;
        const counter = &self.jet_count[side];
        counter.* +%= 1;
        const cfg = world.attack(w.attack);
        if (cfg.alternate != model.none and counter.* % cfg.swap_every == 0) w.attack = cfg.alternate;
        const a = world.attack(w.attack);
        try world.addShot(emit(world, w, index, a, target, offset, self.volley, 0, .{}));
        if (a.duplicates) |q| if (counter.* % q.interval == 0) {
            for (0..q.count) |n| {
                var extra = emit(world, w, index, a, target, offset, self.volley, 0, .{});
                const f = @as(f32, @floatFromInt(n)) / @as(f32, @floatFromInt(@max(1, q.count - 1)));
                extra.dir = extra.dir.rotated((f - 0.5) * q.angle);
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
            self.last_bloon_pos = world.bloons.items[i].pos;
            self.heading = direction(world, w, self.last_bloon_pos.add(aim.offset)).rotation();
        }
    }

    // last_period is nonzero only for a simple reload with a known origin.
    pub fn readyAtRate(self: *const Cycle, period: u32) u32 {
        if (self.last_period == 0 or self.ready < self.last_period) return self.ready;
        return self.ready - self.last_period +| period;
    }

    // These modifiers have enough state to repeat CalcRateFrames when
    // a mutator changes between shots, without acquiring a new target.
    fn dynamicReload(w: model.Weapon, a: *const model.Attack) bool {
        if (w.momentum != model.none) return true;
        const rules = a.rules orelse return false;
        return rules.factors.len == 1 and rules.factors[0].kind == .leak;
    }

    // Weapon.UpdatedModel (f43470) refreshes a live reload using the
    // previous emission. Life loss alone does not trigger UpdatedModel.
    pub fn refreshRate(self: *Cycle, world: *const World, w: model.Weapon) void {
        if (self.last_period == 0 or self.ready < self.last_period) return;
        const id = if (w.variants) |variants| variants[world.data.allies[w.recipient].state.mask()] else w.attack;
        const active = world.attack(id);
        const period = if (dynamicReload(w, active))
            self.timing.adjust(world, w, active, w.pos, 0, false).period
        else
            active.period;
        self.ready = self.readyAtRate(period);
        self.last_period = period;
    }

    pub fn advance(self: *Cycle, world: *World, index: u32, forced: ?bloon.Aim) !void {
        const w = &world.data.weapons[index];
        if (world.attack(w.attack).orbit_display) |display| try self.blades.process(world, index, display);
        // Weapon.Emit (f40350) carries frameTarget.lastBloonPosition.
        // During the windup keep the last valid position, before movement.
        if (self.pending) |aim| self.trackThrow(world, w.*, aim);
        if (w.variants != null and w.momentum == model.none) self.refreshRate(world, w.*);
        // Static weapons have no per-tick work while reloading. Moving
        // mounts, charged beams, queued bursts and dispensers still update.
        if (world.tick < (if (self.pending != null) self.due else self.ready) and
            self.delayed == null and w.orbit == null and w.grave == model.none and w.activation == null and
            (world.rabbit == null or world.rabbit.?.slot != index))
        {
            const base = world.attack(w.attack);
            if (base.spin == 0 and base.turn == 0 and base.line == null and base.supply == null) return;
        }
        try self.fireAs(world, index, forced, w.*);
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
            w.attack = world.data.graves[w.grave].attack(world.attack(w.attack).levels, w.attack);
        const a = world.attack(w.attack);
        if (a.magus != .any) {
            const manager = if (world.magus) |*q| q else return;
            if (w.owner != manager.owner or !manager.permits(a.magus, world.clock)) return;
        }
        if (world.corvus) |*c| {
            if (index == c.slot) {
                if (c.haunted_mana != null or c.spells.active(.Recovery)) return;
                w.mode = .Strong;
            }
        }
        if (a.spin != 0) {
            self.spin += a.spin;
            if (self.spin >= 360) self.spin -= 360;
        }
        if (a.trance != null) w.mode = .First;
        if (a.submerged) |submerge| if (submerge != (w.mode == .Submerge)) return;
        var awaiting_points = false;
        if (a.supply) |supply| {
            // TrackTargetSupplier.Process (11347d0) and TargetSelectedPoint.Process
            // (111c5b0) populate a new fallback or selected-point cache after
            // the first weapon check. A visible bloon can still take priority.
            awaiting_points = self.dispenser.order == null and (supply.fallback or (supply.targeting(w.mode) == .TargetSelectedPoint and supply.offset != 0));
            // TrackTargetSupplier.ThrowCacheUpdated (1134800) requests
            // fresh points on a model change, retaining currentPoint.
            const mask = if (coating) |state| state.mask() else 0;
            if (mask != self.supply_mask) self.dispenser.order = null;
            self.supply_mask = mask;
            try self.dispenser.prepare(world, w, a, index);
        }
        if (self.delayed) |*burst| {
            try burst.advance(world, index, w.air);
            if (burst.remaining == 0) self.delayed = null;
        }
        if (a.line) |line| self.beam.advance(line.speed);
        const control = if (w.control != model.none) &world.controls[w.control] else null;
        var fixed = if (a.turn != 0 and w.mode != .TargetIndependant)
            (control orelse return error.MissingPointer).follow(world, w, a)
        else if (w.activation) |trigger|
            trigger.aim(world, w)
        else
            null;
        const animation_done = self.pending != null;
        if ((if (animation_done) self.due else self.ready) > world.tick) return;
        // BananaPeelLimitProjectile.FilterEmission (f8fca0) and
        // ProjectilesCreated (f8fe50) consume picked objects, not dollars.
        const peels = if (w.peels != 0) @import("../economy/farmer.zig").ammo(world, w.owner) orelse return else null;
        if (peels) |remaining| if (remaining.* < w.peels) return;
        self.initialized = true;
        if (a.undead) |q| {
            if (w.grave == model.none) return error.InvalidGrave;
            return q.emit(world, w, index, self);
        }
        if (a.shark_launcher and (self.drag != null or self.limited_until > world.tick or
            @import("shark.zig").traveling(world, w.owner))) return;
        if (a.ward) |ward| if (ward.limited(world, w.owner)) return;
        if (a.trap) |trap| {
            if (trap.limited(world, w.owner, &self.limited_until)) return;
            if (a.supply != null and a.supply.?.point_only) w.mode = .TargetSelectedPoint;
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
        var target = if (forced != null) forced else self.pending;
        var lost_during_windup = false;
        if (a.airborne) {
            if (world.data.aircraft[w.air].drone != null) target = world.aircraft[w.air].drone.aim orelse return;
            if (w.controller and world.aircraft[w.air].pilot != null)
                target = world.aircraft[w.air].focus(world, w, a) orelse return;
            const air = world.aircraft[w.air];
            if (a.over_track) {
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
                    target = .{ .point = .{ .pos = point, .rotation = self.heading } };
                } else if (i == null or world.bloons.items[i.?].invulnerable) target = null;
            }
        }
        var count: u32 = 0;
        if ((a.submerged orelse false) or (a.continuous and !a.airborne)) {
            target = .{ .point = .{ .pos = w.pos, .height = w.height, .rotation = self.spin } };
        } else if (w.follow_cursor) {
            const p = world.data.pointer;
            target = .{ .point = .{ .pos = p, .height = world.data.terrain.elevation(p), .rotation = 0 } };
        } else if (fixed) |p| {
            if (!animation_done or w.mode != .TargetSelectedPoint) target = .{ .point = p };
        } else if (target == null and a.trojan > 0) {
            target = try bloon.randomTarget(world, w, a);
        } else if (target == null and a.mixture != null) {
            target = a.mixture.?.select(world, w, a.reach);
        } else if (target == null and a.deployment != null) {
            if (w.sites.len == 0) return;
            self.next_site = if (self.next_site +| 1 < w.sites.len) self.next_site + 1 else 0;
            target = .{ .point = w.sites[self.next_site] };
        } else if (target == null and a.supply != null and a.supply.?.enabled(w.mode)) {
            if (a.supply.?.fallback) {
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
                const spot = try self.dispenser.target(world, w, a, index, selected_point);
                if (spot) |p| {
                    var aim = p;
                    // RotateToTarget.ApplyRotation (110ce60) also consumes
                    // position targets. The eject offset uses this heading.
                    if (a.rotates) aim.rotation = direction(world, w, p.pos).rotation();
                    target = .{ .point = aim };
                }
            }
        } else if (target == null and world.corvus != null and world.corvus.?.slot == index) {
            target = world.corvus.?.hauntTarget(world, w, a);
        } else if (target == null) {
            const count_visible = a.rules != null and a.rules.?.factors.len > 0;
            target = if (a.requires != 0) self.alternate(world, w, a) else bloon.select(world, w, a, null, if (count_visible) &count else null);
        }
        if (a.rules != null and a.rules.?.empty_clip) {
            // BurstWeaponIncreasingArcBehavior.Process (f91c90) can see
            // a newly shortened reload after Weapon.Process has run.
            // On the next tick the queued point replaces even a valid
            // target (f41f80), at the previous bearing and height 20.
            if (!animation_done and self.clip != 0 and self.ready < world.tick and self.last_point != null) {
                var point = self.last_point.?;
                point.height = 20;
                target = .{ .point = point };
            } else if (target) |t| {
                if (t.point == null) {
                    const enemy = Target.resolve(world, t) orelse return;
                    self.last_point = .{ .pos = enemy.pos, .rotation = direction(world, w, enemy.pos.add(t.offset)).rotation() };
                }
            } else if (self.clip != 0 and self.last_point != null) {
                target = .{ .point = self.last_point };
            }
        }
        if (!animation_done) self.had_valid_target = target != null;
        const selected = target orelse {
            if (a.ward) |ward| self.ready = world.tick +| ward.retry;
            return;
        };
        var b = Target.resolve(world, selected) orelse return;
        if (self.sentry != model.none and a.rotates and b.index != null) {
            // RotateToTarget.ApplyRotation (110ce60) stores the local
            // angle first. UpdatePositionFromParent then adds the base.
            const base = self.sentry_rotation;
            const heading = direction(world, w, b.pos.add(selected.offset)).rotation();
            b.rotation = base + (heading - base);
        }
        b.lost_during_windup = lost_during_windup;
        // Target.IsValid (d06b60) rejects a reused object with a new ID.
        // ArriveAtTarget.SetTarget (fad7e0) still subscribes to that live
        // object before testing validity. Destruction before first travel
        // can replace the invalid target with a fixed point (facb50).
        if (lost_during_windup) {
            b.retained = pending_target;
            if (a.arrival != null) {
                if (pending_target.live(world)) |i| b.id = world.bloons.items[i].id;
            }
        }
        // BloonDistanceRateBonus.GetRate (f901e0) independently asks
        // for Close and measures Target.GetPosition, including offsets.
        var rate_point = b.pos;
        if (a.rules) |rules| for (rules.factors) |factor| {
            if (factor.kind != .distance) continue;
            var close = w;
            close.mode = .Close;
            if (bloon.select(world, close, a, null, null)) |aim| {
                if (Target.resolve(world, aim)) |nearest| rate_point = nearest.pos.add(aim.offset);
            }
            break;
        };
        const rate = self.timing.adjust(world, w, a, rate_point, count, !animation_done);
        // Weapon.Process clears animationStartedAt and calls SpawnDart on
        // completion. Losing the original target cannot start a second windup.
        if (!animation_done) {
            // Weapon.Process (f41f80) stamps ordinary weapons with
            // roundTime.elapsed, which excludes idle menu ticks.
            self.last_emission = world.clock;
            self.ready = world.tick +| rate.period;
            self.last_period = if ((a.burst == 1 or w.momentum != model.none) and a.random_rate == 0 and
                (a.period == rate.period or dynamicReload(w, a))) rate.period else 0;
            if (a.enables != 0) self.signal = .{ .tick = world.tick, .aim = selected };
            if (a.animation > 0) {
                self.pending = selected;
                if (b.index) |i| self.pending_target = .capture(&world.bloons.items[i], world);
                self.trackThrow(world, w, selected);
                self.due = world.tick +| @as(u32, @intCast(a.animation));
                return;
            }
        }
        if (world.rabbit) |*rabbit| if (rabbit.slot == index) {
            rabbit.strike(world, b.pos, rate.period);
            w.pos = b.pos;
            w.height = b.height;
        };
        if (a.trap) |trap| if (trap.scatter != null) try @import("trap.zig").Rules.replace(world, w.owner);
        if (world.streak) |*s| if (s.id == w.owner) {
            s.fired(world.clock);
        };
        if (a.mana_change != 0 and world.magus != null) world.magus.?.fired(a.mana_change);
        const fire_index = world.fires.items.len;
        // RandomRate.ProjectilesCreated (fb56c0) offsets the last emission.
        if (a.random_rate != 0) {
            const delay = world.rng.between(0, a.random_rate);
            self.ready +|= delay;
            self.last_emission +|= delay;
        }
        // SpawnDart observes animationStartedAt after Process clears it.
        const owner = if (self.sentry != model.none) @import("sentry.zig").key(self.sentry) else if (w.air != model.none and world.data.aircraft[w.air].circle != null and @import("subtower.zig").Phoenix.owns(w))
            @import("subtower.zig").Phoenix.id(w.owner)
        else
            w.owner;
        try world.fires.append(world.alloc, .{ .owner = owner, .attack = w.attack, .rate = rate.period, .offset = a.animation, .last = self.last_emission });
        if (w.ammo != 0) {
            self.spent_ammo += 1;
            if (self.spent_ammo >= w.ammo) world.rebind = true;
        }
        if (a.pause_others != 0) {
            for (world.data.weapons[world.data.early..world.data.firing], world.data.early..) |other, i| {
                if (other.owner != w.owner or i == index) continue;
                const c = &world.cycles[i];
                const wake = world.tick +| a.pause_others +| 1;
                if (wake > c.ready) c.last_period = 0;
                c.ready = @max(c.ready, wake);
                if (c.pending != null) c.due = @max(c.due, wake);
            }
        }
        const first_volley = self.volley;
        // AlternateProjectile.GetAnimation (f8e240) advances the counter
        // once per throw. GetProjectile (f8e680) reads it for every pellet.
        const alternate_attack = if (a.alternates.len != 0) self.timing.choose(a.alternates) else if (a.alternate != model.none and (first_volley + 1) % a.swap_every == 0) a.alternate else model.none;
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
        self.fraction += rate.missed;
        while (true) {
            if (a.other != model.none) {
                const j = world.data.aircraft[w.air].jet orelse return error.MissingController;
                const primary = @intFromBool(j.alternate);
                try self.jetVolley(world, w, index, a, b, selected.offset, primary);
                if (j.boost) try self.jetVolley(world, w, index, a, b, selected.offset, primary ^ 1);
                self.volley +%= 1;
                if (self.fraction <= 1) break;
                self.fraction -= 1;
                continue;
            }
            var selected_weapon = w;
            if (alternate_attack != model.none) selected_weapon.attack = alternate_attack;
            selected_weapon.attack = self.timing.select(world, selected_weapon.attack);
            var payload = world.attack(selected_weapon.attack);
            if (payload.delayed) |burst| {
                var pending = @import("air/air.zig").Burst{
                    .due = @max(burst[1], world.tick +| burst[2]),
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
                try pending.advance(world, index, w.air);
                self.delayed = if (pending.remaining == 0) null else pending;
                self.volley +%= 1;
                return;
            }
            var adjusted: model.Attack = undefined;
            if (payload.burst_angles.len > burst_index) {
                adjusted = payload.*;
                adjusted.spread.?.angle = payload.burst_angles[burst_index];
                payload = &adjusted;
            }
            if (peels) |remaining| remaining.* -|= w.peels;
            const rolls = try world.rolls(payload);
            if (payload.multi_instant != 0) {
                // MultiInstantEmission takes one target list at emission time.
                var used: [128]u32 = undefined;
                var aim = selected;
                for (0..payload.multi_instant) |i| {
                    if (i != 0) aim = bloon.selectRemaining(world, w, payload, null, null, used[0..i], false) orelse break;
                    const victim = Target.resolve(world, aim) orelse break;
                    used[i] = victim.id;
                    var child = emit(world, selected_weapon, index, payload, victim, aim.offset, self.volley, 0, .{});
                    child.pierce = self.timing.emittedPierce(child.pierce);
                    try world.addShot(child);
                }
                self.volley += 1;
                break;
            }
            // EmissionWithOffsets.Emit (f2d230) only advances the
            // marker for the primary volley. A fractional double shot
            // uses the same marker, including on the following cycle.
            const same_marker = payload.markers.len > 0 and payload.dispersion == null and !payload.closest_marker;
            const marker_volley = if (same_marker) first_volley else self.volley;
            for (0..payload.count) |i| {
                const roll = if (rolls.len > 0) rolls[i] else emission.Roll{};
                var shot = emit(world, selected_weapon, index, payload, b, selected.offset, marker_volley, @intCast(i), roll);
                shot.sentry = self.sentry;
                if (w.sky != null) @import("sky.zig").modify(world, index, &shot);
                if (payload.random_rotation) _ = world.rng.next();
                if (payload.random_angle != 0) shot.dir = shot.dir.rotated(world.rng.single() * payload.random_angle - payload.random_angle * 0.5);
                shot.pierce = self.timing.emittedPierce(shot.pierce);
                if (payload.rules) |rules| if (rules.life_pierce) |life| {
                    shot.pierce += self.timing.extra(life, world.lives, shot.pierce);
                };
                if (payload.line) |line| {
                    // LineProjectileEmission.Emit (f35860) uses the
                    // direction from the eject point for a targeted line
                    // without a separate display rotation.
                    const end = b.pos.add(selected.offset);
                    if (b.index != null and !line.tower_rotation and line.from_target == 0) {
                        const ray = end.sub(shot.pos);
                        if (ray.len2() > 0) shot.dir = Vec.forward(ray.rotation());
                    }
                    try self.beam.emit(world, line, &shot, selected_weapon.pos, end);
                    // The line resolves immediately and disables further
                    // collisions. The projectile remains until Age expires.
                    if (shot.pierce > 0) try world.addShot(shot);
                    try world.flush();
                } else if (payload.instant) {
                    // InstantDamageEmission.Emit (f33870) accepts a position.
                    // Process (f33bc0) collides only if the target still has a bloon.
                    shot.factory_slot = try world.shot_factory.instant(world.alloc, world.shots.items);
                    shot.pos = b.pos;
                    // SpawnDart (f42d40) emits the entire fractional volley
                    // before InstantDamageEmission.Process (f33bc0). Each
                    // Emit (f33870) overwrites the single pending projectile.
                    // Earlier projectiles remain in the collision factory.
                    if (self.fraction > 1) {
                        shot.height = b.height;
                        try world.addShot(shot);
                        continue;
                    }
                    if (b.index) |victim| if (world.bloons.items[victim].hp != 0) {
                        if (payload.vine) |age| {
                            const layer = world.data.layers[world.bloons.items[victim].layer];
                            const duration = (@sqrt(layer.leak) + 1 + layer.vine_bonus) * 0.125;
                            self.ready = @max(self.ready, world.tick +| age +| @as(u32, @intFromFloat(duration * 60)));
                        }
                        try damage.strike(world, &shot, victim);
                    };
                    if (shot.pierce > 0 and payload.at_target and payload.only_target and payload.bounce == null and b.index != null) {
                        // InstantDamageEmission.Process (f33bc0) delivers
                        // one collision. Instant.Process (fe79d0) follows a
                        // surviving target with the original circle offset.
                        shot.pos = b.pos.add(selected.offset);
                        try world.addShot(shot);
                    } else if (shot.pierce > 0 and shot.motion.bounce_due != null) {
                        // The collision callback runs at birth. The first
                        // RetargetOnContact.Process turn is next tick.
                        if (!payload.at_target) shot.elapsed = 1;
                        try world.addShot(shot);
                    } else if (payload.triggers.len != 0) {
                        // Instant collisions bypass Shot.advance, but still
                        // exhaust the projectile (fc9cd0). This can spawn
                        // a persistent area at the impact position.
                        if (shot.pierce != 0) try shot.trigger(world, .expire, null, false);
                        try shot.trigger(world, .exhaust, null, false);
                    }
                    try world.flush();
                } else {
                    try world.addShot(shot);
                }
                if (payload.rules) |rules| if (rules.heat) |heat| {
                    if (self.timing.heat >= heat.threshold and b.index != null) {
                        const victim = &world.bloons.items[b.index.?];
                        if (victim.hp > 0) {
                            try @import("../bloons/status.zig").attach(world, victim, heat.burn, index, 0);
                            const area = @import("../combat/projectile.zig").Emission{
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
                if (payload.paired != model.none) {
                    if (w.scrapper != model.none) world.scrappers[w.scrapper].direction = shot.dir;
                    var secondary = w;
                    secondary.attack = payload.paired;
                    try world.addShot(emit(world, secondary, index, world.attack(payload.paired), b, selected.offset, self.volley, @intCast(i), .{}));
                }
            }
            if (w.fragments.len > 0) try w.fragments[0].create(world, index);
            if (a.bonus_projectile) |q| try self.bonus.volley(world, index, q);
            // RandomTargetSpread.Emit (f3d0d0) advances its marker only
            // once per frame. Extra emissions use the next marker.
            if ((!same_marker and payload.dispersion == null and a.alternate == model.none) or self.volley == first_volley) self.volley += 1;
            if (self.fraction <= 1) break;
            self.fraction -= 1;
        }
        // SpawnDart (f42d40) dispatches ProjectilesCreated once after
        // all extra emissions from the fractional rate accumulator.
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
};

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

fn launch(world: *World, w: model.Weapon, slot: u32, a: *const model.Attack, b: Target, offset: Vec, volley: u32, i: u32, roll: emission.Roll) Launch {
    const point = b.pos.add(offset);
    var delta = direction(world, w, point);
    if (delta.x == 0 and delta.y == 0) delta.x = 1;
    // GetEjectPosition (f40cb0) uses the display rotation. Rotating
    // attacks on the same ground tower share that transform. A later
    // attack without RotateToTarget can still have a local eject offset.
    const display = if (!a.airborne and b.index != null)
        @import("abilities/casting.zig").primary(world.data.weapons, w.owner)
    else
        null;
    const previous = if (!w.controller and display != null) world.cycles[display.?].heading else 0;
    var rotation: f32 = b.rotation orelse if (a.rotates or !world.cached) delta.rotation() else previous;
    // EmissionWithOffsets.Emit (f2d230) resolves FireFromAirUnit before
    // rotating both the marker offsets and the projectile direction.
    if (a.airborne and (a.aim_at_bloon or (w.controller and world.aircraft[w.air].pilot != null) or
        (a.markers.len != 0 and !a.closest_marker))) rotation = world.aircraft[w.air].angle;
    // RotateToTarget.ApplyRotation (110ce60) adds additionalRotation
    // in degrees. GetEjectPosition (f40cb0) rotates by that stored angle
    // once. Composing two unit vectors rounds the ejection point twice.
    const mounted = rotation + a.mount;
    var dir = Vec.forward(mounted);
    if (a.rotates and display != null) {
        world.cycles[display.?].heading = rotation;
    } else if (w.controller and slot < world.cycles.len and b.index != null and !a.aim_at_bloon) {
        world.cycles[slot].heading = delta.rotation();
    }
    const marker = if (a.spread_markers) i else volley;
    var eject = if (a.markers.len == 0) a.eject else a.markers[marker % a.markers.len];
    if (a.closest_marker) {
        // EmissionClosestOffset.Emit (f29820) rotates each marker by
        // the source heading, then minimizes planar target distance.
        rotation = if (@import("abilities/casting.zig").primary(world.data.weapons, w.owner)) |main| world.cycles[main].heading else 0;
        dir = Vec.forward(rotation);
        var nearest = std.math.inf(f32);
        for (a.markers) |m| {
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
    const side = ejectOffset(if (circular) Vec.forward(world.aircraft[w.air].angle) else dir, eject);
    // RandomTargetSpread.Emit (f3d0d0) passes its rotated marker to
    // BaseEmit directly. Without markers it uses the world eject point.
    var pos = if (a.dispersion != null and a.markers.len != 0) side else w.pos.add(side);
    if (circular and b.index != null and !a.arc_emission)
        dir = Vec.forward(point.sub(pos).rotation());
    if (a.mount != 0 or a.bearing != 0) {
        rotation = mounted + a.bearing;
        dir = Vec.forward(rotation);
    }
    if (a.parallel) |spread| {
        pos = pos.add(emission.parallelOffset(dir, spread, a.count, i));
    }
    const air_arc = a.arc_emission and a.airborne;
    if (a.spread != null or a.count > 1 or a.rotation_offset != 0 or a.offset != 0 or (air_arc and a.use_air_rotation)) {
        // ArcEmission.GetDirection (f27180) starts from the attack's
        // transform, independently of FireFromAirUnit's eject transform.
        const facing = if (air_arc and a.use_air_rotation) world.aircraft[w.air].angle else if (air_arc and a.continuous) a.mount + a.bearing else rotation;
        dir = emission.direction(a, roll, facing, i);
        pos = pos.add(roll.pos);
    }
    // EmissionRotationOffBloonDirection.OnEmit (f2b5d0) reads the
    // live center from the bloon after resolving the eject transform.
    // This changes the projectile's direction without turning its owner.
    if (a.aim_at_bloon and b.index != null) dir = Vec.forward(b.pos.sub(pos).rotation());
    // EmissionArcRotationOffTowerDirection.OnEmit (f27ce0) reads
    // the direction of the newly created projectile, after arc spread.
    if (a.post_bearing) |angle| dir = Vec.forward(dir.rotation() + angle);
    if (a.rotation_cone > 0) {
        const delta_angle = @as(f32, @floatCast(world.rng.double() * a.rotation_cone)) - a.rotation_cone * 0.5;
        dir = dir.rotated(delta_angle);
    }
    return .{ .pos = pos, .dir = dir, .height = w.height + eject[2] };
}

fn emit(world: *World, w: model.Weapon, slot: u32, a: *const model.Attack, b: Target, offset: Vec, volley: u32, i: u32, roll: emission.Roll) Shot {
    const start = launch(world, w, slot, a, b, offset, volley, i, roll);
    const point = b.pos.add(offset);
    var pos = start.pos;
    const ttl = a.duration(&world.rng);
    const dir = if (a.zero_rotation) Vec{ .y = 1 } else start.dir;
    // Emission.BaseEmit (f2dd80) raises the eject point to the target's
    // underlying surface. On a split, the position can still carry the
    // previous layer's elevation while the model already describes a child.
    const elevation = if (b.index) |j| world.data.layers[world.bloons.items[j].layer].heightOffset() else 0;
    // A fireWithoutTarget volley uses a synthetic point for direction
    // only. Target.GetPosition fails, so BaseEmit skips the Z clamp.
    const surface = if (b.retained.id != 0) b.retained.surface(world) else b.height - elevation;
    var height = if (a.continuous and b.index == null) start.height else @max(start.height, surface);
    var aim = point;
    var end_height = b.height;
    if (a.dispersion) |spread| {
        // RandomTargetSpread.Emit retargets the projectile after BaseEmit.
        // ArriveAtTarget keeps the original eject position for its arc.
        aim = point.add(Vec.randomOffset(&world.rng, spread));
        end_height = world.data.terrain.elevation(aim);
    } else if (a.at_target and a.arrival == null and a.supply == null and (!a.only_target or a.instant)) {
        if (a.instantWrapper()) |instant| {
            // Direct hits start on the targeted circle. A fixed Instant
            // instead moves from the eject point on its first process turn.
            if (!instant.fixed) {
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
        .inherit_camo = a.inherit_camo and b.camo,
    };
    if (a.triggers.len > 0) {
        const ref: EmissionTarget = if (b.index) |idx| .capture(&world.bloons.items[idx], world) else b.retained;
        shot.retainTarget(a, ref);
    }
    // TravelAlongPath.SetTarget (101bb00) snapshots the actual target's
    // path and progress, which can differ from the tower's nearest point.
    if (a.carry) |q| if (b.index) |target_index| {
        const victim = world.bloons.items[target_index];
        shot.motion.rail = .{ .path = victim.path, .distance = victim.distance, .offset = .{}, .dz = 0, .reverse = q.reverse };
    };
    if (a.frost_tracking) |q| {
        shot.step = q.minimum;
        if (a.emitters) |mask| if (@import("frost.zig").Tracking.origin(world, w.pos, b.pos, mask)) |provider| {
            shot.pos = provider.pos;
            shot.origin = provider.pos;
            shot.height = provider.height;
        };
    }
    if (a.pool_every != 0) shot.motion.force_pool = (volley + 1) % a.pool_every == 0;
    if (a.curvy != null and roll.turn == 0) shot.motion.turn_sign = if (world.rng.next() & 1 == 0) 1 else -1;
    if (a.rules) |rules| if (rules.crit_roll) |crit| {
        const distance = model.roundEven(@sqrt(w.pos.sub(point).len2()));
        shot.motion.crit_chance = crit[0] + distance * crit[1];
    };
    if ((a.dispersion != null or (a.at_target and a.supply != null)) and a.arrival == null) {
        shot.motion.end = if (a.dispersion != null) aim else b.pos;
        shot.motion.end_z = if (a.dispersion != null) end_height else b.height;
    }
    if (a.instantWrapper() != null) {
        shot.motion.end = point;
        shot.motion.end_z = b.height;
    }
    if (a.arrival) |arrival| {
        arrival.initialize(&shot, aim, end_height);
        // SetTarget (fad7e0) zeros the duration for an invalid initial
        // target. Process (face00) skips its position write and expires
        // at the eject point. The display still sets the eject heading.
        if (b.lost_during_windup and a.dispersion == null) {
            shot.motion.end = pos;
            shot.motion.end_z = height;
            shot.motion.duration = 0;
        }
    }
    if (a.sentries.len != 0) shot.motion.deployment_rotation = b.rotation orelse dir.rotation();
    if (a.sentries.len == 4) shot.motion.choice = @import("sentry.zig").expert(world);
    return shot;
}
