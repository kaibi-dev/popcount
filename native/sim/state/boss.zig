const model = @import("../../catalog/model.zig");
const none = model.none;
const Bloon = @import("../../catalog/types/bloon.zig").Bloon;
const Vec = @import("../../core/track.zig").Vec;
const World = @import("../world.zig").World;
const Spec = @import("../../catalog/types/boss.zig").Spec;
const std = @import("std");

pub const Actor = struct {
    id: u32,
    rule: u32,
    parent: u32 = none,
    maximum: u32,
    lowest: u32,
    skulls: u32 = 0,
    armour: u32 = 0,
    immunity: u32 = 0,
    speed: f32 = 1,
    invulnerable: bool = false,
    started: u32,
    next: u32 = none,
    release: u32 = none,
    reflect: u32 = 0,
    pulse: bool = false,
    portal: Portal = .{},
    grave: Grave = .{},
    heat: Heat = .{},
    segment: Segment = .{},

    pub fn spec(s: *const Actor, w: *const World) *const Spec {
        return &w.data.encounters[s.rule];
    }

    pub fn bloon(s: *const Actor, w: *const World) ?*Bloon {
        return &w.bloons.items[w.indexOf(s.id) orelse return null];
    }

    pub fn setInvulnerable(s: *Actor, w: *const World, b: *Bloon, active: bool) void {
        s.invulnerable = active;
        b.invulnerable = active;
        if (!active) b.affect(w.data.paths[b.path], w.data.layers[b.layer]);
    }
};

pub const Portal = struct {
    camo_tag: u64 = 0,
    dash_to: ?f32 = null,
    redirect: ?f32 = null,
    restore: u32 = none,
    throw: u32 = none,
    suppressed: bool = false,
};

pub const Grave = struct {
    drain: u32 = none,
    regrow: u32 = none,
    tier: u32 = 0,
    waiting: bool = false,
    seen_soul: bool = false,
    drain_pending: bool = false,
};

pub const Heat = struct {
    value: f32 = 0,
    last_hit: u32 = 0,
    active_until: u32 = 0,
    cooldown: u32 = 0,
};

pub const Segment = struct {
    counted: u32 = 0,
    rebuild: u32 = none,
};

pub const Batch = struct {
    owner: u32,
    path: u32,
    wave: u32,
    layer: u32,
    origin: enum { parent, entrance, segment } = .parent,
    started: u32,
    count: u32 = 1,
    index: u32 = 0,
    interval: f32 = 0,
    spacing: f32 = 0,
    immunity: u32 = 0,
    hp: ?u32 = null,
    ahead: f32 = 0,
    min: f32 = 0,
    max: f32 = 0,
    animation: u32 = 0,
    protected: bool = false,
    action: u32 = 0,

    pub fn due(q: Batch) u32 {
        const i: f32 = @floatFromInt(q.index);
        const delay = if (q.origin == .entrance) i * q.spacing else i * q.interval * 60;
        return q.started +| @as(u32, @intFromFloat(delay));
    }
};

pub const Flight = struct {
    id: u32,
    from: Vec,
    to: Vec,
    height: f32,
    curve: u8,
    rotation: ?f32 = null,
    started: u32,
    frames: u32,
};

pub const Target = struct {
    owner: i64,
    name: []const u8,
    pos: Vec,
    worth: f32,
    paragon: bool,
    innate_camo: bool,
    stunned_until: u32 = 0,
    locked_until: u32 = 0,
};

pub const Zone = struct {
    pos: Vec,
    radius: f32,
    expires: u32,
    rate: f32,
    range: f32,
};

pub const Ball = struct {
    owner: u32,
    target: i64,
    pos: Vec,
};

pub const Event = struct {
    current: u32 = model.none,
    deadline: u32 = 0,
    final: bool = false,
    won: bool = false,
    blocked_until: u32 = 0,
};

pub const Session = struct {
    pub const Destroyed = struct { id: u32, layer: u32, path: u32, hp: u32, distance: f32 };
    event: Event = .{},
    info: []const @import("../../catalog/types/schedule.zig").LayerInfo = &.{},
    destroyed: std.ArrayList(Destroyed) = .empty,
    next_layers: ?[]const model.Layer = null,
    cloned_speed: std.AutoHashMapUnmanaged(u32, struct { layer: u32, speed: f32, previous_hp: ?u32 = null }) = .empty,
    changed: bool = false,
    actors: std.ArrayList(Actor) = .empty,
    batches: std.ArrayList(Batch) = .empty,
    flights: std.ArrayList(Flight) = .empty,
    curves: std.AutoHashMapUnmanaged(u64, u8) = .empty,
    roster: []Target = &.{},
    zones: std.ArrayList(Zone) = .empty,
    balls: std.ArrayList(Ball) = .empty,
    wind: std.AutoHashMapUnmanaged(u32, u32) = .empty,
    failed: bool = false,

    pub fn refresh(s: *Session, w: *World) void {
        s.changed = true;
        w.rebind = true;
    }

    pub fn stunned(s: *const Session, owner: i64, clock: u32) bool {
        const t = s.lookup(owner) orelse return false;
        return t.stunned_until > clock;
    }

    pub fn locked(s: *const Session, owner: i64, clock: u32) bool {
        for (s.balls.items) |q| if (q.target == owner) return true;
        const t = s.lookup(owner) orelse return false;
        return t.locked_until > clock;
    }

    pub fn lookup(s: *const Session, owner: i64) ?*Target {
        for (s.roster) |*t| if (t.owner == owner) return t;
        return null;
    }

    pub fn actor(s: *const Session, b: *const Bloon) *Actor {
        return &s.actors.items[b.encounter];
    }
};

pub fn burn(w: *const World, shot: *@import("projectile.zig").Shot) void {
    for (w.boss.actors.items) |*s| {
        if (s.heat.active_until <= w.clock or s.bloon(w) == null) continue;
        const q = s.spec(w).behavior.Blastapopoulos;
        if (shot.step > 0) shot.ttl = @min(shot.ttl, q.burn);
    }
}
