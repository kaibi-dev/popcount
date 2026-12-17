//! HoverMovement.Process, ApplyMovement and its three simulation events.
const std = @import("std");
const model = @import("../../catalog/model.zig");
const Vec = @import("../../core/track.zig").Vec;
const World = @import("../../sim/world.zig").World;
const air = @import("air.zig");
const bloon = @import("../../bloons/bloon.zig");

pub const Setup = struct {
    reach: f32,
    minimum: f32,
    min_turn: f32,
    decelerate: f32,
    accel: f32,
    brake: f32,
    limited: bool,
    patrol: f32,
    speed: f32,
    suction: f32,
    radius: f32,
    cooldown: i32,
    refresh: u32,
    red: f32,
    rainbow: f32,
    bfb: f32,
    cap: f32,
    duration: u32,
    terrain: f32,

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
        var attack = world.attack(w.attack).*;
        attack.global = !h.limited;
        attack.reach = h.reach;
        const aim = bloon.select(world, w, &attack, null, null) orelse return w.pos;
        return world.bloons.items[world.indexOf(aim.id) orelse return w.pos].pos;
    }
};

pub const State = struct {
    speed: f32 = 0,
    boost: f32 = 0,
    remaining: u32 = 0,
    cooldown: u32 = 0,
    charged: u32 = 0,
};

pub fn advance(wing: *air.State, world: *const World, s: air.Setup, h: Setup, w: model.Weapon) void {
    const v = &wing.hover;
    v.remaining -|= 1;
    if (v.remaining == 0) v.boost = 0;
    const inside = wing.pos.sub(w.pos).len2() < h.reach * h.reach;
    v.charged -|= 1;
    if (h.cooldown > 0) {
        v.cooldown -|= 1;
        if (inside and v.cooldown == 0 and v.charged == 0) {
            for (world.bloons.items) |b| {
                if (b.hp == 0 or b.invulnerable or wing.pos.sub(b.pos).len2() > h.radius * h.radius) continue;
                v.charged = @intCast(h.cooldown);
                v.cooldown = v.charged;
                break;
            }
        }
    }
    var target = h.goal(world, wing, s, w, inside);
    if (target.x == wing.pos.x and target.y == wing.pos.y) target.y -= 1;
    var scale = (1 + v.boost) * h.surface(world, wing.pos);
    if (v.charged != 0) scale *= h.speed;
    const dt = scale * (1.0 / 60.0);
    const heading = @rem(wing.angle, 360);
    const delta = air.deltaAngle(heading, target.sub(wing.pos).rotation());
    const turn = s.turn + (h.min_turn - s.turn) * (v.speed / s.speed);
    wing.angle = heading + std.math.clamp(delta, -turn * dt, turn * dt);
    const accel = if (@abs(delta) > h.decelerate * 0.5) -h.brake else h.accel;
    v.speed = std.math.clamp(v.speed + accel * dt, h.minimum, s.speed);
    // ApplyMovement samples forward before changing the rotation.
    wing.pos = wing.pos.add(Vec.forward(heading).scaled(v.speed * dt));
    wing.pos.x = std.math.clamp(wing.pos.x, -150, 150);
    wing.pos.y = std.math.clamp(wing.pos.y, -116, 116);
}

pub fn popped(world: *World, b: *const bloon.Bloon, layer: model.Layer) void {
    const destroyed = layer.children.len == 0;
    if (!destroyed and layer.kind != .Rainbow and layer.kind != .Bfb) return;
    for (world.aircraft, world.data.aircraft) |*wing, setup| {
        const h = setup.hover orelse continue;
        const dz = b.height(world) - 250;
        if (h.duration == 0 or (h.limited and b.pos.sub(wing.pos).len2() + dz * dz > h.reach * h.reach)) continue;
        const amount = if (destroyed) h.red else if (layer.kind == .Rainbow) h.rainbow else h.bfb;
        wing.hover.boost = @min(h.cap, wing.hover.boost + amount);
        wing.hover.remaining = h.duration;
    }
}

pub fn leaked(world: *World) void {
    for (world.aircraft, world.data.aircraft) |*wing, setup| {
        if (setup.hover) |h| wing.hover.cooldown -|= h.refresh;
    }
}
