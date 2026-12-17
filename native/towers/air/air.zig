//! Aircraft update before their tower's weapons. The footprint stays on the ground.
const std = @import("std");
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

fn truncate(value: f32) f32 {
    return @trunc(value * 1000) / 1000;
}

pub fn deltaAngle(a: f32, b: f32) f32 {
    const difference = b - a;
    const v = std.math.clamp(difference - @floor(difference / 360) * 360, 0, 360);
    return if (v > 180) v - 360 else v;
}

const Plane = struct {
    width: f32,
    height: f32,
    reverse: bool,
    catch_up: f32,
    take_off: f32,
    exponent: f32,

    fn length(p: Plane, mode: model.Target) f32 {
        const radius = if (mode == .Centered) @sqrt(0.5 * (p.width * p.width + p.height * p.height)) else p.width;
        const circumference = @as(f32, std.math.tau) * radius;
        return if (mode == .FigureEight or mode == .FigureInfinite) circumference * 2 else circumference;
    }

    fn orbit(p: Plane, mode: model.Target, t: f32) Vec {
        const eight = mode == .FigureEight or mode == .FigureInfinite;
        var degrees = @as(f32, if (p.reverse) -360 else 360) * t;
        if (eight) degrees = if (t < 0.5) degrees * 2 + 180 else -degrees * 2;
        const dir = Vec.forward(degrees);
        var pos = Vec{ .x = dir.y * p.width, .y = dir.x * p.height };
        if (eight) {
            pos.x += if (t < 0.5) p.width else -p.width;
            if (mode == .FigureEight) pos = pos.rotated(90);
        }
        if (mode == .Centered) return pos;
        return .{ .x = truncate(pos.x), .y = truncate(pos.y) };
    }
};

pub const Heli = struct {
    pursuit: ?f32,
    switch_distance: f32,
    strafe: f32,
    repel_radius: f32,
    repel_force: f32,
    force: f32,
    end_force: f32,
    slow: f32,
    stop: f32,
    minimum: f32,
    tilt: f32,
};

const Fighter = struct {
    trigger: f32,
    flyover: f32,
    view: f32,
};

const Pilot = struct {
    timer: u32,
    locked: u32,
    offset: Vec,
    refresh: u32,
    flyover: ?Vec,

    fn target(p: Pilot, world: *const World) ?Vec {
        const i = world.indexOf(p.locked) orelse return null;
        const b = &world.bloons.items[i];
        return if (b.invulnerable) null else b.pos;
    }
};

pub const Pattern = struct {
    mode: model.Target,
    plane: Plane,
};

pub const Config = struct {
    speed: f32,
    turn: f32,
    patterns: []const Pattern = &.{},
    wing: ?wingmonkey.Config = null,
    hover: ?hover.Setup = null,
    jet: ?@import("jet.zig").Config = null,
    lock: bool = false,
    heli: ?Heli = null,
    fighter: ?Fighter = null,
    circle: ?f32 = null,

    pub fn setup(c: Config, mode: model.Target, home: Vec, radius: f32, points: []const Vec, delay: u32) !Setup {
        var initial = State{
            .pos = home,
            .velocity = .{},
            .angle = 90,
            .phase = 0,
            .following = true,
            .taking_off = true,
            .waypoint = 0,
            .delay = delay,
        };
        if (c.circle) |orbit_radius| {
            initial.angle = 0;
            initial.taking_off = false;
            var best: f32 = std.math.inf(f32);
            for (0..360) |i| {
                const d = circlePoint(@intCast(i), orbit_radius).sub(home).len2();
                if (d < best) {
                    best = d;
                    initial.circle_index = @intCast(i);
                }
            }
        }
        if (c.fighter != null) {
            initial.pilot = .{ .timer = 15, .locked = 0, .offset = .{}, .refresh = 0, .flyover = null };
            initial.angle = 0;
            initial.taking_off = false;
        }
        var cfg = Setup{ .initial = initial, .speed = c.speed, .turn = c.turn, .mode = mode, .points = points, .heli = c.heli, .fighter = c.fighter, .circle = c.circle, .hover = c.hover };
        if (c.jet) |jet| {
            cfg.jet = .{ .config = jet, .range = radius };
            cfg.initial.taking_off = false;
        }
        if (cfg.hover) |*h| {
            h.reach = radius;
            cfg.initial.hover.cooldown = @intCast(@max(h.cooldown, 0));
            // HoverMovement.Initialise (105c770) writes 180, then
            // AirUnit.Attatched (100c7d0) copies the parent transform.
            cfg.initial.angle = 0;
            cfg.initial.taking_off = false;
        }
        for (c.patterns) |pattern| if (pattern.mode == mode) {
            cfg.plane = pattern.plane;
            // AirUnit.Attatched (100c7d0) copies the ground transform.
            // PathMovement.Process sets the heading on the first movement.
            cfg.initial.angle = 0;
            break;
        };
        if (mode == .Wingmonkey) cfg.wing = .{ .config = c.wing orelse return error.MissingFlightPattern };
        if (!cfg.valid()) return error.InvalidAircraft;
        return cfg;
    }
};

fn truncated(v: Vec) Vec {
    return .{ .x = truncate(v.x), .y = truncate(v.y) };
}

pub const Setup = struct {
    initial: State,
    delivery: ?Vec = null,
    retreat: ?Vec = null,
    reinforcement: bool = false,
    jet: ?@import("jet.zig").Setup = null,
    drone: ?@import("drones.zig").Setup = null,
    mode: model.Target,
    points: []const Vec,
    speed: f32,
    turn: f32,
    plane: ?Plane = null,
    wing: ?wingmonkey.Flight = null,
    heli: ?Heli = null,
    hover: ?hover.Setup = null,
    fighter: ?Fighter = null,
    circle: ?f32 = null,

    pub fn valid(s: Setup) bool {
        if (s.points.len > 2 or s.points.len > 0 and s.initial.waypoint >= s.points.len) return false;
        if (s.wing) |flight| return s.mode == .Wingmonkey and flight.config.valid() and s.plane == null and s.jet == null and s.circle == null and s.heli == null and s.hover == null and s.fighter == null;
        if ((s.fighter == null) != (s.initial.pilot == null)) return false;
        if (s.jet) |q| return q.config.valid() and s.speed > 0 and s.fighter == null and s.heli == null and s.plane == null and s.hover == null and s.circle == null;
        if (s.circle) |r| return s.fighter == null and s.heli == null and s.plane == null and s.hover == null and r > 0 and s.speed > 0 and s.initial.circle_index < 360;
        if (s.fighter) |p| return s.heli == null and s.plane == null and s.hover == null and
            s.speed > 0 and s.turn > 0 and p.trigger > 0 and p.flyover > p.trigger and p.view > 0;
        if (s.hover) |h| return s.heli == null and s.plane == null and s.speed > 0 and
            h.minimum <= s.speed and h.min_turn >= 0 and h.min_turn <= s.turn and h.terrain > 0 and h.speed > 0;
        if ((s.heli == null) == (s.plane == null)) return false;
        if (s.plane) |p| return p.width > 0 and p.height > 0 and p.take_off >= 0;
        const h = s.heli.?;
        return h.end_force > 0 and h.slow > h.stop and h.stop >= 0;
    }
};

fn circlePoint(index: u32, radius: f32) Vec {
    const v = Vec.forward(@floatFromInt(index));
    return .{ .x = v.y * radius, .y = v.x * radius };
}

pub const State = struct {
    circle_index: u32 = 0,
    pos: Vec,
    height: f32 = 250,
    velocity: Vec,
    angle: f32,
    phase: f32,
    taking_off: bool,
    following: bool,
    waypoint: u32,
    destination: ?Vec = null,
    hover: hover.State = .{},
    delay: u32 = 0,
    parked: bool = false,
    pilot: ?Pilot = null,
    wing: wingmonkey.Pilot = .{},
    jump: ?@import("jet.zig").Jump = null,
    drone: @import("drones.zig").Pilot = .{},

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
            self.orbit(radius, s.speed * step, s.turn);
        } else if (s.fighter) |cfg| {
            self.steer(world, s, cfg, w.pos);
        } else if (s.wing) |flight| {
            wingmonkey.advance(self, world, flight, w);
        } else if (s.plane) |p| {
            // PathMovement.Process (10a57a0) writes Z with the new XY.
            self.height = 250;
            self.plane(s, p, w.pos);
        } else if (s.hover) |h| {
            hover.advance(self, world, s, h, w);
        } else {
            self.heli(world, s, s.heli.?, w);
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
        if (world.tick >= p.refresh or p.target(world) == null) {
            const cone: ?bloon.Cone = if (cfg.view < 360) .{ .dir = dir, .half = cfg.view * 0.5, .center = self.pos } else null;
            const selected = bloon.select(world, w, a, cone, null);
            p.refresh = world.tick +| 15;
            p.offset = if (selected) |aim| aim.offset else .{};
            p.locked = if (selected) |aim| aim.id else 0;
            return selected;
        }
        if (cfg.view < 360 and @abs(dir.angleTo(p.target(world).?.sub(self.pos))) > cfg.view * 0.5) return null;
        return .{ .id = p.locked, .offset = p.offset };
    }

    // FighterMovement.Process, ApplyMovement (0x10521e0 and 0x1050ea0).
    // The next path refresh waits for a flyover to finish.
    fn steer(self: *State, world: *const World, s: Setup, cfg: Fighter, home: Vec) void {
        const p = &self.pilot.?;
        p.timer +|= 1;
        if (p.flyover == null and p.timer >= 15) {
            p.timer = 0;
            self.destination = if (p.target(world)) |pos| pos.add(p.offset) else home;
        }
        const goal = truncated(p.flyover orelse self.destination orelse home);
        const delta = goal.sub(self.pos);
        const heading = self.angle + deltaAngle(self.angle, delta.rotation()) * s.turn;
        const dir = Vec.forward(heading);
        self.pos = truncated(self.pos.add(dir.scaled(s.speed * step)));
        self.angle = truncated(dir).rotation();
        if (delta.len2() <= cfg.trigger * cfg.trigger) {
            p.flyover = if (p.flyover != null) null else self.pos.add(Vec.forward(self.angle).scaled(cfg.flyover));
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

    fn goalFor(self: *State, world: *World, s: Setup, h: Heli, w: model.Weapon) Vec {
        if (s.drone) |drone| {
            const goal = self.drone.guide(world, drone, w, self.pos, h.pursuit.?, self.destination);
            self.destination = goal;
            return goal;
        }
        if (s.mode == .Pursuit and h.pursuit != null) {
            var best: f64 = std.math.inf(f64);
            for (world.bloons.items) |b| {
                if (b.hp == 0 or b.invulnerable) continue;
                const layer = world.data.layers[b.layer];
                if (layer.camo and !world.attack(w.attack).camo) continue;
                const path = world.data.paths[b.path];
                const left = @as(f64, path.leak) - b.distance;
                if (left >= best) continue;
                best = left;
                const reach = h.pursuit.? + layer.radius * 0.5;
                const d = @min(b.distance + reach, path.length);
                const cache = world.caches[b.path];
                self.destination = if (world.cached) cache.sample(d) else path.point(cache, d);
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
        return world.data.economy.cursor orelse self.pos;
    }

    fn repulsion(self: State, world: *const World, index: u32, h: Heli) Vec {
        var total = Vec{};
        var force: f32 = 0;
        var count: f32 = 0;
        for (world.aircraft, world.data.aircraft, 0..) |other, config, i| {
            if (index == i or config.heli == null) continue;
            const d = distance(self.pos, other.pos);
            if (d >= h.repel_radius) continue;
            total = total.add(other.pos);
            force += (@as(f32, @floatCast(h.repel_radius - d)) / h.repel_radius) * h.repel_force;
            count += 1;
        }
        if (count == 0) return .{};
        const away = self.pos.sub(.{ .x = total.x / count, .y = total.y / count });
        const magnitude = @sqrt(away.len2());
        if (magnitude == 0) return .{};
        const unit = Vec{ .x = away.x / magnitude, .y = away.y / magnitude };
        return unit.scaled(force / count);
    }

    fn heli(self: *State, world: *World, s: Setup, h: Heli, w: model.Weapon) void {
        const goal = s.delivery orelse s.retreat orelse self.goalFor(world, s, h, w);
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
        const acceleration = if (s.retreat != null) unit.scaled(force) else unit.scaled(force).add(self.repulsion(world, w.air, h));
        self.velocity = self.velocity.add(acceleration.scaled(step));
        const speed = @sqrt(self.velocity.len2());
        if (speed > cap) self.velocity = self.velocity.scaled(cap / speed);
        self.pos = self.pos.add(self.velocity.scaled(step));
        if (!s.reinforcement) {
            self.pos.x = std.math.clamp(self.pos.x, -150, 150);
            self.pos.y = std.math.clamp(self.pos.y, -116, 116);
        }
        if (goal.sub(self.pos).len2() >= h.strafe * h.strafe)
            self.angle += deltaAngle(self.angle, unit.rotation()) * std.math.clamp(s.turn, 0, 1);
    }
};

pub const Burst = struct {
    due: u32,
    remaining: u32,
    interval: u32,
    attack: u32,

    ground: ?struct { pos: Vec, dir: Vec, height: f32, target: u32, offset: Vec } = null,

    // EmissionOverTime.Process (f2a9f0) updates the ejection point for
    // aircraft. A ground volley keeps the point saved by Emit (f2a680).
    pub fn advance(b: *Burst, world: *World, index: u32, wing: u32) !void {
        if (b.due > world.tick or b.remaining == 0) return;
        const payload = world.attack(b.attack);
        const pos = if (b.ground) |g| g.pos else world.aircraft[wing].pos;
        var direction = if (b.ground) |g| g.dir else Vec.forward(world.aircraft[wing].angle);
        if (b.ground) |g| if (world.indexOf(g.target)) |i| {
            const delta = world.bloons.items[i].pos.add(g.offset).sub(pos);
            if (delta.len2() > 0) direction = delta.scaled(1 / @sqrt(delta.len2()));
        };
        try world.addShot(.{
            .weapon = index,
            .attack = b.attack,
            .id = world.next_shot,
            .pos = pos,
            .origin = pos,
            .dir = direction,
            .height = if (b.ground) |g| g.height else world.aircraft[wing].height,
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
};
