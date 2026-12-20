//! Aircraft update before their tower's weapons. The footprint stays on the ground.
const std = @import("std");
const specs = @import("../../catalog/types/air.zig");
const model = @import("../../catalog/model.zig");
const track = @import("../../core/track.zig");
const World = @import("../../sim/world.zig").World;
const hover = @import("hover.zig");
const wingmonkey = @import("wingmonkey.zig");
const bloon = @import("../../bloons/bloon.zig");
const Vec = track.Vec;
const step: f32 = 1.0 / 60.0;

fn distance(a: Vec, b: Vec) f64 {
    const x = @as(f64, a.x) - b.x;
    const y = @as(f64, a.y) - b.y;
    return @sqrt(x * x + y * y);
}

const truncate = specs.truncate;

pub fn deltaAngle(a: f32, b: f32) f32 {
    const difference = b - a;
    const v = std.math.clamp(difference - @floor(difference / 360) * 360, 0, 360);
    return if (v > 180) v - 360 else v;
}

const Plane = specs.Plane;
pub const Heli = specs.Heli;
const Fighter = specs.Fighter;
const Pilot = specs.Pilot;

// RotateToTargetAirUnit.ApplyRotation (110bdf0) faces the live target
// from the aircraft transform. A shorter-range attack has priority.
pub fn faceTarget(world: *World, w: model.Weapon, a: *const model.Attack, point: Vec) void {
    for (world.data.weapons[0..world.data.firing], 0..) |other, i| {
        if (other.air != w.air) continue;
        const tracked = world.cycles[i].tracked orelse continue;
        if (world.indexOf(tracked.id) == null) continue;
        const sibling = world.attack(other.attack);
        if (sibling.reach < a.reach and sibling.has(.rotate_air_unit)) return;
    }
    const air = &world.aircraft[w.air];
    air.angle = point.sub(air.pos).rotation();
}

fn pilotTarget(p: Pilot, world: *const World) ?Vec {
    const i = world.indexOf(p.locked) orelse return null;
    const b = &world.bloons.items[i];
    return if (b.invulnerable) null else b.pos;
}

pub const Pattern = specs.Pattern;
pub const Config = specs.Config;

fn truncated(v: Vec) Vec {
    return .{ .x = truncate(v.x), .y = truncate(v.y) };
}

pub const Setup = specs.Setup;
const circlePoint = specs.circlePoint;
pub const State = specs.State;

pub fn advance(self: *State, world: *World, w: model.Weapon) void {
    self.parked = self.delay != 0;
    if (self.parked) {
        self.delay -= 1;
        return;
    }
    const s = world.data.aircraft[w.air];
    if (s.jet != null) {
        @import("jet.zig").advance(self, world, s, w);
    } else if (s.circle) |radius| {
        orbit(self, radius, s.speed * step, s.turn);
    } else if (s.fighter) |cfg| {
        steer(self, world, s, cfg, w.pos, false);
    } else if (s.wing) |flight| {
        wingmonkey.advance(self, world, flight, w);
    } else if (s.plane) |p| {
        // PathMovement.Process (10a57a0) writes Z with the new XY.
        self.height = 250;
        plane(self, s, p, w.pos);
    } else if (s.hover) |h| {
        hover.advance(self, world, s, h, w);
    } else {
        heli(self, world, s, s.heli.?, w);
    }
}

// PathMovementFromScreenCenter.Process (10a44b0) compares squared
// distance to five speed steps, advancing at most one waypoint per tick.
fn orbit(self: *State, radius: f32, speed: f32, turn: f32) void {
    var goal = circlePoint(self.circle_index, radius);
    if (goal.sub(self.pos).len2() < speed * 5) {
        self.circle_index = (self.circle_index + 1) % 360;
        goal = circlePoint(self.circle_index, radius);
    }
    const direction = goal.sub(self.pos);
    // Vector3.MoveTowards (1287890) divides each component before
    // multiplying by speed. The heading comes from the rounded step
    // actually taken, which differs from the vector to the waypoint.
    const before = self.pos;
    const squared = direction.len2();
    if (squared <= speed * speed) {
        self.pos = goal;
    } else {
        const len = @sqrt(squared);
        self.pos = before.add(.{ .x = direction.x / len * speed, .y = direction.y / len * speed });
    }
    self.angle += deltaAngle(self.angle, self.pos.sub(before).rotation()) * turn;
}

// FighterPilotPattern.SearchForTarget ranks against the carrier's
// location. FilterTargetAngle uses the fighter's own transform.
pub fn focus(self: *State, world: *const World, w: model.Weapon, a: *const model.Attack) ?bloon.Aim {
    const cfg = world.data.aircraft[w.air].fighter.?;
    const p = &self.pilot.?;
    const dir = Vec.forward(self.angle);
    if (world.tick >= p.refresh or pilotTarget(p.*, world) == null) {
        const cone: ?bloon.Cone = if (cfg.view < 360) .{ .dir = dir, .half = cfg.view * 0.5, .center = self.pos } else null;
        const selected = bloon.select(world, w, a, cone, null);
        p.refresh = world.tick +| 15;
        p.offset = if (selected) |aim| aim.offset else .{};
        p.locked = if (selected) |aim| aim.id else 0;
        return selected;
    }
    if (cfg.view < 360 and @abs(dir.angleTo(pilotTarget(p.*, world).?.sub(self.pos))) > cfg.view * 0.5) return null;
    return .{ .id = p.locked, .offset = p.offset };
}

// FighterMovement.Process, ApplyMovement (0x10521e0 and 0x1050ea0).
// The next path refresh waits for a flyover to finish.
// GetPursuitDestination (10f1d00) performs its own search, even when
// the pilot's weapon is reloading and the previous target has leaked.
pub fn fighter(self: *State, world: *World, w: model.Weapon) void {
    const p = &self.pilot.?;
    const s = world.data.aircraft[w.air];
    if (p.flyover == null and p.timer >= 14) _ = focus(self, world, w, world.attack(w.attack));
    steer(self, world, s, s.fighter.?, w.pos, true);
}

fn steer(self: *State, world: *const World, s: Setup, cfg: Fighter, home: Vec, launched: bool) void {
    const p = &self.pilot.?;
    p.timer +|= 1;
    if (p.flyover == null and p.timer >= 15) {
        p.timer = 0;
        self.destination = if (pilotTarget(p.*, world)) |pos| pos.add(p.offset) else home;
    }
    const goal = truncated(p.flyover orelse self.destination orelse home);
    const delta = goal.sub(self.pos);
    const heading = self.angle + deltaAngle(self.angle, delta.rotation()) * s.turn;
    const dir = Vec.forward(heading);
    self.pos = truncated(self.pos.add(dir.scaled(s.speed * step)));
    self.angle = truncated(dir).rotation();
    if (delta.len2() <= cfg.trigger * cfg.trigger) {
        p.flyover = if (p.flyover != null) null else self.pos.add(Vec.forward(self.angle).scaled(if (launched) cfg.flyover * 2 else cfg.flyover));
    }
}

fn plane(self: *State, s: Setup, p: Plane, origin: Vec) void {
    if (self.taking_off and p.take_off > 0) {
        self.phase += step / p.take_off;
        if (self.phase >= 1) {
            self.phase -= 1;
            self.following = false;
            self.taking_off = false;
        }
    } else {
        self.taking_off = false;
        self.phase += (s.speed / p.length(s.mode)) * step;
        if (self.phase >= 1) self.phase -= 1;
    }
    const offset = if (self.taking_off) Vec{
        .x = s.speed * 0.5 * p.take_off * @as(f32, @floatCast(std.math.pow(f64, self.phase, p.exponent))),
    } else p.orbit(s.mode, self.phase);
    const center = if (s.mode == .Centered and !self.taking_off)
        (if (s.points.len != 0) s.points[0] else Vec{})
    else
        origin;
    const goal = center.add(offset);
    const displacement = goal.sub(self.pos);
    const angle = displacement.rotation();
    if (self.following) {
        self.pos = goal;
        self.angle = angle;
        return;
    }
    const delta = deltaAngle(self.angle, angle);
    const turn = s.turn * step;
    const heading = self.angle + std.math.clamp(delta, -turn, turn);
    const speed = s.speed * p.catch_up;
    const pos = self.pos.add(Vec.forward(heading).scaled(speed).scaled(step));
    self.pos = .{ .x = truncate(pos.x), .y = truncate(pos.y) };
    self.angle = truncate(heading);
    if (displacement.len2() <= speed * step * speed * step and
        @abs(deltaAngle(self.angle, angle)) < 25) self.following = true;
}

// PursuitSetting.GetPursuitDestination (1106350) wraps the remaining
// travel along the first edge hit, in Map.WrapLineAroundMapEdge order.
pub fn pursuitPoint(from: Vec, to: Vec) ?Vec {
    if (@abs(to.x) <= 150 and @abs(to.y) <= 116) return to;
    const delta = to.sub(from);
    const edges = [_][4]f32{ .{ -150, -116, 300, 0 }, .{ 150, 116, 0, -232 }, .{ -150, 116, 300, 0 }, .{ -150, 116, 0, -232 } };
    for (edges) |edge| {
        const start = Vec{ .x = edge[0], .y = edge[1] };
        const side = Vec{ .x = edge[2], .y = edge[3] };
        const d = side.cross(delta);
        if (d == 0) continue;
        const diff = from.sub(start);
        const t = (1 / d) * diff.cross(delta);
        const u = (1 / d) * diff.cross(side);
        if (t < 0 or t > 1 or u < 0 or u > 1) continue;
        var hit = start.add(side.scaled(t));
        const remaining = @sqrt(delta.len2()) - @sqrt(hit.sub(from).len2());
        if (side.x == 0) {
            hit.y += if (delta.y < 0) -remaining else remaining;
        } else hit.x += if (delta.x < 0) -remaining else remaining;
        return hit;
    }
    return null;
}

// HeliGroupOffset.Update/GetAvailableOffset (136c380, 136bfe0)
// enumerate the base tower family in factory order for each target
// mode. ComancheDefenceHeli shares the HeliPilot formation.
fn groupOffset(world: *const World, index: u32, s: Setup) Vec {
    var ordinal: u32 = 0;
    var count: u32 = 0;
    for (world.data.aircraft, 0..) |other, i| {
        if (other.heli == null or other.drone != null or other.mode != s.mode) continue;
        if (i == index) ordinal = count;
        count += 1;
    }
    return @import("drones.zig").formation(ordinal, count);
}

fn goalFor(self: *State, world: *World, s: Setup, h: Heli, w: model.Weapon) Vec {
    if (s.drone) |drone| {
        const goal = @import("drones.zig").guide(&self.drone, world, drone, w, self.pos, h.pursuit.?, self.destination);
        self.destination = goal;
        return goal;
    }
    if (s.mode == .Pursuit and h.pursuit != null) {
        // PathSupplierHeli.Targets (10feb80) gives GetPursuitTarget
        // (1106850) the path's published order. GetPursuitDestination
        // (1106350) projects from the selected actor's current position.
        var query = world.attack(w.attack).*;
        query.global = true;
        query.through = true;
        var pilot = w;
        pilot.mode = .First;
        if (bloon.select(world, pilot, &query, null, null)) |aim| {
            const b = world.bloons.items[world.indexOf(aim.id).?];
            const layer = world.data.layers[b.layer];
            const path = world.data.paths[b.path];
            const reach = h.pursuit.? + layer.radius * 0.5;
            const d = @min(b.distance + reach, path.length);
            const cache = world.caches[b.path];
            const to = if (world.cached) cache.sample(d) else path.point(cache, d);
            // FindPursuitDestination (1056220) adds the offset before
            // clamping to the map. Keep the last goal between targets.
            if (pursuitPoint(b.pos, to)) |p| self.destination = p.add(groupOffset(world, w.air, s));
        }
        const target = self.destination orelse self.pos;
        return .{ .x = std.math.clamp(target.x, -150, 150), .y = std.math.clamp(target.y, -116, 116) };
    }
    if (s.mode == .PatrolPoints and s.points.len != 0) {
        if (distance(self.pos, s.points[self.waypoint]) < h.switch_distance)
            self.waypoint = @intCast((self.waypoint + 1) % s.points.len);
        return s.points[self.waypoint];
    }
    if (s.mode == .LockInPlace and s.points.len != 0) return s.points[0];
    // FindFollowTouchDestination (1056000) resumes the pad's initial
    // touch point when EndCustomMovement releases a Door Gunner trip.
    return world.data.economy.cursor orelse if (s.mode == .FollowTouch) w.pos else self.pos;
}

fn repulsion(self: State, world: *const World, index: u32, h: Heli) Vec {
    var total = Vec{};
    var force: f32 = 0;
    var count: f32 = 0;
    const drone = world.data.aircraft[index].drone != null;
    // HeliEnter/HeliExit (1056e80, 1056f30) keep a list in entry
    // order. GetRepulsionVector (1056b10) accumulates live offsets in
    // that order, which matters when three or more aircraft overlap.
    var order: [32]usize = undefined;
    var n: usize = 0;
    for (world.aircraft, world.data.aircraft, 0..) |other, config, i| {
        if (index == i or config.heli == null) continue;
        if (drone == (config.drone != null) and (drone or i < order.len) and n < order.len) {
            const entered = self.drone.entered[other.drone.ordinal];
            if (entered == 0) continue;
            var j = n;
            while (j != 0 and self.drone.entered[world.aircraft[order[j - 1]].drone.ordinal] > entered) : (j -= 1) order[j] = order[j - 1];
            order[j] = i;
            n += 1;
            continue;
        }
        if (self.pos.sub(other.drone.before).len2() >= h.repel_radius * h.repel_radius) continue;
        const diff = self.pos.sub(other.pos);
        total = total.add(diff);
        force += ((h.repel_radius - @sqrt(diff.len2())) / h.repel_radius) * h.repel_force;
        count += 1;
    }
    for (order[0..n]) |i| {
        const diff = self.pos.sub(world.aircraft[i].pos);
        total = total.add(diff);
        force += ((h.repel_radius - @sqrt(diff.len2())) / h.repel_radius) * h.repel_force;
        count += 1;
    }
    if (count == 0) return .{};
    const magnitude = @sqrt(total.len2());
    if (magnitude == 0) return .{};
    const unit = Vec{ .x = total.x / magnitude, .y = total.y / magnitude };
    return unit.scaled(force / count);
}

fn heli(self: *State, world: *World, s: Setup, h: Heli, w: model.Weapon) void {
    // Attatched (1055a00) registers the repulsion zone before
    // Process (10581b0). Membership uses the sampled positions,
    // while GetRepulsionVector (1056b10) reads live transforms.
    if (s.drone == null) {
        self.drone.before = self.pos;
        for (world.aircraft, world.data.aircraft, 0..) |other, cfg, j| {
            if (j >= self.drone.entered.len) break;
            if (j == w.air or cfg.heli == null or cfg.drone != null) continue;
            const entered = &self.drone.entered[j];
            if (self.pos.sub(other.drone.before).len2() >= h.repel_radius * h.repel_radius) entered.* = 0 else if (entered.* == 0) {
                entered.* = world.tick;
            }
        }
    }
    const goal = s.delivery orelse s.retreat orelse goalFor(self, world, s, h, w);
    const delta = Vec{ .x = goal.x - self.pos.x, .y = @floatCast(@as(f64, goal.y) - self.pos.y + h.tilt) };
    const len = @sqrt(delta.len2());
    if (delta.len2() <= h.stop * h.stop) {
        self.velocity = .{};
        return;
    }
    const unit = Vec{ .x = delta.x / len, .y = delta.y / len };
    const force = (1 - @sqrt(self.velocity.len2()) / h.end_force) * h.force;
    var cap = s.speed;
    if (len < h.slow) cap *= h.minimum + (len - h.stop) / (h.slow - h.stop) * (1 - h.minimum);
    const acceleration = if (s.retreat != null) unit.scaled(force) else unit.scaled(force).add(repulsion(self.*, world, w.air, h));
    self.velocity = self.velocity.add(acceleration.scaled(step));
    const speed = @sqrt(self.velocity.len2());
    if (speed > cap) self.velocity = self.velocity.scaled(cap / speed);
    self.pos = self.pos.add(self.velocity.scaled(step));
    // CreateDefenceHeli (1037bf0) clears canMoveOutsideScreen.
    if (s.retreat == null) {
        self.pos.x = std.math.clamp(self.pos.x, -150, 150);
        self.pos.y = std.math.clamp(self.pos.y, -116, 116);
    }
    // HeliMovement.UpdateRotation yields to applied attack rotations.
    for (world.data.weapons[0..world.data.firing], 0..) |other, i| {
        if (other.air != w.air) continue;
        const tracked = world.cycles[i].tracked orelse continue;
        if (world.indexOf(tracked.id) != null) return;
    }
    if (goal.sub(self.pos).len2() >= h.strafe * h.strafe)
        self.angle += deltaAngle(self.angle, unit.rotation()) * std.math.clamp(s.turn, 0, 1);
}

pub const Burst = specs.Burst;

// EmissionOverTime.Process (f2a9f0) updates the ejection point for
// aircraft. A ground volley keeps the point saved by Emit (f2a680).
pub fn advanceBurst(b: *Burst, world: *World, index: u32, wing: u32) !void {
    if (b.due > world.tick or b.remaining == 0) return;
    const payload = world.attack(b.attack);
    const pos = if (b.ground) |g| g.pos else world.aircraft[wing].pos;
    var direction = if (b.ground) |g| g.dir else Vec.forward(world.aircraft[wing].angle);
    // Alternate emissions use the attack transform (GetDirection,
    // f2e790) for the whole burst, including the first deferred dart.
    var height = if (b.ground) |g| g.height else world.aircraft[wing].height;
    if (b.ground) |g| if (world.indexOf(g.target)) |i| {
        const enemy = &world.bloons.items[i];
        if (!world.attack(world.data.weapons[index].attack).has(.alternates)) {
            const delta = enemy.pos.add(g.offset).sub(pos);
            if (delta.len2() > 0) direction = delta.scaled(1 / @sqrt(delta.len2()));
        }
        // BaseEmit (f2dd80) clamps Z at each emission. A split can
        // change the layer offset before the live position updates.
        height = @max(height, @import("../../bloons/geometry.zig").height(enemy, world) - world.data.layers[enemy.layer].heightOffset());
    };
    try world.addShot(.{
        .weapon = index,
        .attack = b.attack,
        .id = world.next_shot,
        .pos = pos,
        .origin = pos,
        .dir = direction,
        .height = height,
        .target = if (b.ground) |g| g.target else 0,
        .ttl = payload.duration(&world.rng),
        .pierce = payload.pierce,
        .radius = payload.radius,
        .step = payload.step,
    });
    world.next_shot += 1;
    b.remaining -= 1;
    b.due = world.tick +| b.interval;
}
