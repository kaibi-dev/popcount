//! WingmonkeyPattern and WingmonkeySimulation, build 27219645. The
//! aircraft keeps its normal path phase during the temporary flight mode.
//! Each leader chooses targets. Two wingmen steer towards offsets from
//! its last movement destination, even when the leader is still turning.
const std = @import("std");
const air = @import("air.zig");
const model = @import("../../catalog/model.zig");
const sim = @import("../../sim/match.zig");
const Vec = @import("../../core/track.zig").Vec;
const World = @import("../../sim/world.zig").World;
const Bloon = @import("../../bloons/bloon.zig").Bloon;
const dt: f32 = 1.0 / 60.0;

pub const Config = struct {
    speed: f32,
    turn: f32,
    trigger: f32,
    flyover: f32,
    bank: f32,
    smoothing: f32,
    delay: f32,
    adjacent: f32,
    overshoot: f32,
    grouping: bool,

    pub fn valid(c: Config) bool {
        return c.speed > 0 and c.turn > 0 and c.turn <= 1 and c.trigger > 0 and
            c.flyover > c.trigger and c.delay > 0 and c.bank >= 0 and c.smoothing >= 0 and
            c.smoothing <= 1 and c.adjacent >= 0 and c.adjacent <= 180 and c.overshoot >= 0;
    }
};

pub const Flight = struct {
    config: Config,
    order: u64 = 0,
    leader: u32 = model.none,
    offset: Vec = .{},
};

// OnTowerSetToWingmonkey (126f820) appends in selection order. Leaving
// removes the entry, so selling a leader promotes its first surviving wingman.
pub fn join(m: *sim.Match, t: *sim.Tower) void {
    m.wing_sequence += 1;
    t.wing_order = m.wing_sequence;
}

fn earlier(setups: []const air.Setup, a: u32, b: u32) bool {
    return setups[a].wing.?.order < setups[b].wing.?.order;
}

// GetGroupIndex (126f240), GetGroupOffset (126f2b0), GetLeader (126f4d0).
// The model constructor at 160aa60 supplies spacingX=20, spacingY=-10.
pub fn group(alloc: std.mem.Allocator, setups: []air.Setup) !void {
    var members: std.ArrayList(u32) = .empty;
    for (setups, 0..) |*setup, index| {
        const flight = setup.wing orelse continue;
        if (flight.config.grouping) try members.append(alloc, @intCast(index));
    }
    if (members.items.len < 2) return;
    std.mem.sort(u32, members.items, @as([]const air.Setup, setups), earlier);
    for (members.items, 0..) |index, i| {
        const role = i % 3;
        if (role == 0) continue;
        const flight = &setups[index].wing.?;
        flight.leader = members.items[i - role];
        flight.offset = .{ .x = if (role == 1) 20 else -20, .y = -10 };
    }
}

pub const Pilot = struct {
    target: u32 = 0,
    last_position: ?Vec = null,
    flyover: ?Vec = null,
    recheck: bool = false,
    timer: f32 = 0,
    random_angle: f32 = 0,
    bank: f32 = 0,

    // OnSwitchedTo (1138c20) looks for an existing target immediately.
    // Use the preceding world before the next frame can spawn a new bloon.
    pub fn init(world: ?*const World, config: Config, camo: bool) Pilot {
        const b = if (world) |w| choose(w, camo, null, config) else null;
        return .{
            .target = if (b) |q| q.id else 0,
            .last_position = if (b) |q| q.pos else null,
            .recheck = b == null,
            .timer = config.delay,
        };
    }

    fn find(p: Pilot, world: *const World) ?*const Bloon {
        if (p.target == 0) return null;
        return &world.bloons.items[world.indexOf(p.target) orelse return null];
    }

    // GetRandomFlyoverPosition (11385b0). Both draws are from the shared
    // BufferedRandom. The random point lies about the map origin.
    fn randomDestination(p: *Pilot, world: *World) Vec {
        const negative = world.rng.between(0, 2) == 0;
        const increment = world.rng.single() * 130 + 50;
        p.random_angle += if (negative) -increment else increment;
        return Vec.forward(p.random_angle).scaled(100);
    }
};

// GetBloonTarget (1138330) asks for First with global range. Adjacent
// reacquisition compares the signed Vector3.AngleBetween (1287190) against
// the lower bound in IsBloonAdjacentAndValid (11388f0).
fn choose(world: *const World, camo: bool, adjacent: ?*const air.State, cfg: Config) ?*const Bloon {
    var selected: ?*const Bloon = null;
    var best: f32 = std.math.inf(f32);
    for (world.bloons.items) |*b| {
        if (b.hp == 0 or b.invulnerable) continue;
        if (!camo and world.data.layers[b.layer].camo and !b.revealed) continue;
        const left = world.data.paths[b.path].remaining(b.distance);
        if (left >= best) continue;
        if (adjacent) |s| if (Vec.forward(s.angle).angleTo(b.pos.sub(s.pos)) < cfg.adjacent) continue;
        best = left;
        selected = b;
    }
    return selected;
}

// UpdateMovement (11393d0) projects beyond the target along its path, then
// follows the current heading when the projection runs off the end.
fn project(world: *const World, b: *const Bloon, cfg: Config) Vec {
    const path = world.data.paths[b.path];
    const extra = world.data.layers[b.layer].radius * 0.5 + cfg.overshoot;
    const d = b.distance + extra;
    if (d < 0 or d > path.length) return b.pos.add(Vec.forward(path.heading(b.distance)).scaled(extra));
    const cache = world.caches[b.path];
    return if (world.cached) cache.sample(d) else path.point(cache, d);
}

// ApplyMovement (1137de0). Steering and banking lerp by a per-frame
// coefficient. Only the forward displacement is scaled by elapsed time.
fn move(s: *air.State, cfg: Config, goal: Vec) void {
    const heading = s.angle + air.deltaAngle(s.angle, goal.sub(s.pos).rotation()) * cfg.turn;
    const direction = Vec.forward(heading);
    const rotation = direction.rotation();
    const bank = std.math.clamp((rotation - s.angle) / (cfg.turn / dt) * cfg.bank, -cfg.bank, cfg.bank);
    s.wing.bank += air.deltaAngle(s.wing.bank, bank) * cfg.smoothing;
    s.angle = rotation;
    s.pos = s.pos.add(direction.scaled(dt * cfg.speed));
    s.destination = goal;
}

// Process (1138f40). Losing a target attempts an adjacent replacement
// first. A flyover which reaches its 30-unit gate can acquire any target.
pub fn advance(s: *air.State, world: *World, flight: Flight, w: model.Weapon) void {
    const cfg = flight.config;
    if (flight.leader != model.none) {
        const leader = &world.aircraft[flight.leader];
        const goal = (leader.destination orelse leader.pos).add(flight.offset.rotated(leader.angle));
        move(s, cfg, goal);
        return;
    }
    const camo = world.attack(w.attack).camo;
    const p = &s.wing;
    p.timer -= dt;
    var target = p.find(world);
    if (p.flyover == null) {
        if (target == null) {
            if (p.last_position) |previous| {
                target = choose(world, camo, s, cfg);
                if (target == null) p.flyover = previous;
            } else p.flyover = p.randomDestination(world);
        }
    } else if (p.recheck and p.timer <= 0) {
        if (target != null) {
            p.flyover = null;
            p.recheck = false;
        }
        p.timer = cfg.delay;
    }
    var goal: Vec = .{};
    if (target) |b| {
        p.target = b.id;
        p.last_position = b.pos;
        goal = project(world, b, cfg);
        const delta = goal.sub(s.pos);
        const distance2 = delta.len2();
        if (distance2 <= cfg.trigger * cfg.trigger) {
            const dir = if (distance2 > 0) delta.scaled(1 / @sqrt(distance2)) else Vec{};
            p.flyover = b.pos.add(dir.scaled(cfg.flyover));
            p.target = 0;
        }
    } else {
        p.target = 0;
        p.last_position = null;
    }
    goal = p.flyover orelse goal;
    move(s, cfg, goal);
    if (goal.sub(s.pos).len2() > 30 * 30) return;
    if (choose(world, camo, null, cfg)) |b| {
        p.target = b.id;
        p.last_position = b.pos;
        p.flyover = null;
        p.recheck = false;
    } else {
        p.target = 0;
        p.last_position = null;
        p.flyover = p.randomDestination(world);
        p.recheck = true;
        p.timer = cfg.delay;
    }
}
