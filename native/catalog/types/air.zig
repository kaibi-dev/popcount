const track = @import("../../core/track.zig");
const Vec = track.Vec;
const wingmonkey = @import("aircraft.zig").Wingmonkey;
const hover = @import("aircraft.zig").Hover;
const model = @import("../model.zig");
const std = @import("std");

pub fn truncate(value: f32) f32 {
    return @trunc(value * 1000) / 1000;
}

pub const Plane = struct {
    width: f32,
    height: f32,
    reverse: bool,
    catch_up: f32,
    take_off: f32,
    exponent: f32,

    pub fn length(p: Plane, mode: model.Target) f32 {
        const radius = if (mode == .Centered) @sqrt(0.5 * (p.width * p.width + p.height * p.height)) else p.width;
        const circumference = @as(f32, std.math.tau) * radius;
        return if (mode == .FigureEight or mode == .FigureInfinite) circumference * 2 else circumference;
    }

    pub fn orbit(p: Plane, mode: model.Target, t: f32) Vec {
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

pub const Fighter = struct {
    trigger: f32,
    flyover: f32,
    view: f32,
};

pub const Pilot = struct {
    timer: u32,
    locked: u32,
    offset: Vec,
    refresh: u32,
    flyover: ?Vec,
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
    jet: ?@import("aircraft.zig").Jet.Config = null,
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

pub const Setup = struct {
    initial: State,
    delivery: ?Vec = null,
    retreat: ?Vec = null,
    reinforcement: bool = false,
    jet: ?@import("aircraft.zig").Jet.Setup = null,
    drone: ?@import("aircraft.zig").Drones.Setup = null,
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

pub fn circlePoint(index: u32, radius: f32) Vec {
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
    jump: ?@import("aircraft.zig").Jet.Jump = null,
    drone: @import("aircraft.zig").Drones.Pilot = .{},
};

pub const Burst = struct {
    due: u32,
    remaining: u32,
    interval: u32,
    attack: u32,

    ground: ?struct { pos: Vec, dir: Vec, height: f32, target: u32, offset: Vec } = null,
};
