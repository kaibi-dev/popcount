//! HoverMovement.Process, ApplyMovement and its three simulation events.
const std = @import("std");
const model = @import("../../catalog/model.zig");
const Vec = @import("../../core/track.zig").Vec;
const World = @import("../../sim/world.zig").World;
const air = @import("air.zig");
const bloon = @import("../../bloons/bloon.zig");

pub const Setup = @import("../../catalog/types/aircraft.zig").Hover.Setup;

fn surface(h: Setup, world: *const World, pos: Vec) f32 {
    if (h.terrain == 1) return 1;
    for (world.data.terrain.areas) |area| {
        if (area.inside(pos)) return if (area.ground) 1 else h.terrain;
    }
    return h.terrain;
}

fn goal(h: Setup, world: *const World, wing: *air.State, s: air.Setup, w: model.Weapon, inside: bool) Vec {
    if (s.mode == .PatrolPoints) {
        if (s.points.len == 0) return w.pos;
        if (s.points[wing.waypoint].sub(wing.pos).len2() < h.patrol)
            wing.waypoint = @intCast((wing.waypoint + 1) % s.points.len);
        return s.points[wing.waypoint];
    }
    if (h.limited and !inside) return w.pos;
    // Initialise (105c770) takes the first dependent Attack. The air
    // unit may also carry a separate MOAB-only weapon.
    const first = for (world.data.weapons[0..world.data.firing]) |other| {
        if (other.owner == w.owner and other.air == w.air) break other.attack;
    } else w.attack;
    var attack = world.attack(first).*;
    attack.global = !h.limited;
    attack.reach = h.reach;
    const aim = bloon.select(world, w, &attack, null, null) orelse return w.pos;
    return world.bloons.items[world.indexOf(aim.id) orelse return w.pos].pos;
}

pub const State = @import("../../catalog/types/aircraft.zig").Hover.State;

// HoverMovement.Process (105ced0) asks for the closest target from
// the owner, including MOAB hit circles (130ada0 -> 1309fb0).
pub fn charge(wing: *air.State, world: *const World, h: Setup, w: model.Weapon) bool {
    if (h.cooldown <= 0) return false;
    const v = &wing.hover;
    const expired = v.charged == 1;
    v.charged -|= 1;
    v.cooldown -|= 1;
    if (v.cooldown != 0 or v.charged != 0 or wing.pos.sub(w.pos).len2() >= h.reach * h.reach) return expired;
    var query = world.attack(w.attack).*;
    query.reach = h.radius;
    query.global = false;
    query.filter = .{};
    query.camo = true;
    query.through = true;
    var owner = w;
    owner.mode = .Close;
    if (bloon.select(world, owner, &query, null, null) == null) return expired;
    v.charged = @intCast(h.cooldown);
    v.cooldown = v.charged;
    return true;
}

pub fn advance(wing: *air.State, world: *const World, s: air.Setup, h: Setup, w: model.Weapon) void {
    const v = &wing.hover;
    v.remaining -|= 1;
    if (v.remaining == 0) v.boost = 0;
    const inside = wing.pos.sub(w.pos).len2() < h.reach * h.reach;
    var target = goal(h, world, wing, s, w, inside);
    if (target.x == wing.pos.x and target.y == wing.pos.y) target.y -= 1;
    var scale = (1 + v.boost) * surface(h, world, wing.pos);
    if (v.charged != 0) scale *= h.speed;
    const dt = scale * (1.0 / 60.0);
    const heading = @rem(wing.angle, 360);
    const desired = target.sub(wing.pos).rotation();
    const delta = air.deltaAngle(heading, desired);
    const turn = s.turn + (h.min_turn - s.turn) * (v.speed / s.speed);
    // Math.MoveTowardsAngle (125f4d0) returns the original target when
    // the turn fits in one step, even when crossing the wrap boundary.
    const limit = turn * dt;
    wing.angle = if (@abs(delta) < limit) desired else heading + std.math.clamp(delta, -limit, limit);
    const accel = if (@abs(delta) > h.decelerate * 0.5) -h.brake else h.accel;
    v.speed = std.math.clamp(v.speed + accel * dt, h.minimum, s.speed);
    // ApplyMovement samples forward before changing the rotation.
    wing.pos = wing.pos.add(Vec.forward(heading).scaled(v.speed * dt));
    wing.pos.x = std.math.clamp(wing.pos.x, -150, 150);
    wing.pos.y = std.math.clamp(wing.pos.y, -116, 116);
}

// OnBloonDegrade (105ca00) reads the outgoing model once. An empty
// damage result also raises OnBloonDestroy (105cbe0).
pub fn popped(world: *World, b: *const bloon.Bloon, destroyed: bool) void {
    const layer = world.data.layers[b.layer];
    if (!destroyed and layer.kind != .Rainbow and layer.kind != .Bfb) return;
    for (world.aircraft, world.data.aircraft) |*wing, setup| {
        const h = setup.hover orelse continue;
        const dz = @import("../../bloons/geometry.zig").height(b, world) - 250;
        if (h.duration == 0 or (h.limited and b.pos.sub(wing.pos).len2() + dz * dz > h.reach * h.reach)) continue;
        if (layer.kind == .Rainbow or layer.kind == .Bfb) {
            const amount = if (layer.kind == .Rainbow) h.rainbow else h.bfb;
            wing.hover.boost = @min(h.cap, wing.hover.boost + amount);
        }
        if (destroyed) wing.hover.boost = @min(h.cap, wing.hover.boost + h.red);
        wing.hover.remaining = h.duration;
    }
}

pub fn leaked(world: *World) void {
    for (world.aircraft, world.data.aircraft) |*wing, setup| {
        if (setup.hover) |h| wing.hover.cooldown -|= h.refresh;
    }
}
