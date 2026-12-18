const Text = []const u8;
const Vec = track.Vec;
const controls_api = @import("map_features.zig").Controls;
const events_api = @import("map_events.zig");
const Allocator = std.mem.Allocator;
const track = @import("../../core/track.zig");
const place = @import("placement.zig");
const graph = @import("../catalog.zig");
const std = @import("std");

pub const Buff = struct {
    hero: bool = false,
    range: f32 = 0,
    discount: f32 = 0,
    pierce: f32 = 0,
    damage: f32 = 0,
    rate: f32 = 1,
    camo: bool = false,
    normal: bool = false,
    xp: f32 = 1,
    cooldown: f32 = 1,
};

pub const Region = struct {
    buff: Buff = .{},
    area: track.Area,
    enabled: bool,
    wall: ?track.Wall,
    circles: []const [4]f32,
    replacement: ?place.Surface = null,
};

pub const Change = struct { path: u32, point: u32 };

pub const Regen = struct { deactivate: bool, first: u32, step: u32, amount: f32 };

pub const Obstacle = struct {
    regen: ?Regen = null,
    changes: []const Change = &.{},
    resetScale: bool = false,
    last: bool = false,
    id: i64,
    name: Text,
    position: [2]f32,
    active: bool,
    price: u32,
    increases: bool,
    increment: f32,
    destroy: bool,
    stacked: bool,
    regions: []const u32,
    rounds: u32 = 0,
    reward: u32 = 0,

    // Removeable.GetCost (12b0750) rounds up to a multiple of five.
    pub fn cost(q: Obstacle, multiplier: f32, number: u32) f32 {
        const base: f32 = @floatFromInt(q.price);
        if (q.regen) |regen| {
            // LinearRoundBasedCost.CalculateCost (12a5360).
            if (number < regen.first) return base;
            const increases: f32 = @floatFromInt((number - regen.first) / regen.step + 1);
            return base + regen.amount * increases;
        }
        return @ceil((base * if (q.increases) multiplier else 1) / 5) * 5;
    }

    pub fn pos(q: Obstacle) Vec {
        return .{ .x = q.position[0], .y = q.position[1] };
    }
};

pub const Freeze = struct {
    period: u32,
    duration: u32,
    ignore: []const Text,
};

pub const Spec = struct {
    controls: []const controls_api.Control = &.{},
    freeze: ?Freeze = null,
    buffed: bool = false,
    targeting: bool = false,
    power: ?@import("map_features.zig").Towers.Spec = null,
    speed: f32 = 1,
    gizmos: []const @import("map_features.zig").Gizmos.Spec = &.{},
    shots: []const @import("map_features.zig").Fire.Spec = &.{},
    motions: []const @import("map_features.zig").Motion.Spec = &.{},
    regions: []const Region = &.{},
    // Wall enumeration follows hierarchy order, independently of the
    // descending-height order used for placement and tower ownership.
    order: []const u32 = &.{},
    obstacles: []const Obstacle = &.{},
    events: []const events_api.Event = &.{},

    pub fn validate(s: Spec, d: *const graph.Definition, a: Allocator) !void {
        if (s.power) |*q| try q.validate(d);
        if (s.speed <= 0 or s.speed > 1000) return error.InvalidMapSpeed;
        for (s.gizmos) |q| try q.validate(&s, d.lanes.len);
        for (s.shots) |shot| if (shot.attack >= d.setup.attacks.len) return error.InvalidMapWeapon;
        for (s.motions) |motion| try motion.validate(s.regions.len);
        if (s.freeze) |q| if (q.period == 0 or q.duration > q.period) return error.InvalidMapFreeze;
        if (s.regions.len == 0 and s.obstacles.len == 0 and s.order.len == 0 and s.events.len == 0 and s.controls.len == 0 and s.freeze == null) return;
        if (s.regions.len != d.surfaces.len or s.regions.len != s.order.len or s.regions.len > 16384 or s.obstacles.len > 256 or s.events.len > 1024) return error.InvalidMap;
        const seen = try a.alloc(bool, s.regions.len);
        defer a.free(seen);
        @memset(seen, false);
        for (s.regions) |region| {
            const b = region.buff;
            if (b.range < 0 or b.discount < 0 or b.discount > 1 or b.damage < 0 or b.pierce < 0 or b.rate <= 0 or b.xp <= 0 or b.cooldown <= 0) return error.InvalidAreaBuff;
        }
        for (s.order) |i| {
            if (i >= seen.len or seen[i]) return error.InvalidAreaOrder;
            seen[i] = true;
        }
        var ids: std.AutoHashMapUnmanaged(i64, void) = .empty;
        defer ids.deinit(a);
        if (s.controls.len > 256) return error.InvalidMapControl;
        for (s.controls) |c| if (c.id < 0 or (try ids.getOrPut(a, c.id)).found_existing) return error.InvalidMapControl;
        for (s.events) |e| try e.validate(&s, d.lanes.len);
        for (s.obstacles) |o| {
            if (o.regen) |r| if (o.regions.len != 1 or r.step == 0 or r.amount < 0) return error.InvalidObstacle;
            if (o.id < 0 or o.price > 100_000_000 or o.rounds > 10_000 or o.increment < 0 or o.increment > 10000 or
                (try ids.getOrPut(a, o.id)).found_existing) return error.InvalidObstacle;
            for (o.changes) |c| if (c.path >= d.setup.paths.len or c.point >= d.setup.paths[c.path].effects.len) return error.InvalidPathMutation;
            for (o.regions) |i| if (i >= s.regions.len or (!o.destroy and s.regions[i].replacement == null)) return error.InvalidObstacle;
        }
    }
};

pub const inactive = track.Area{
    .height = 0,
    .outer = .{ .bounds = .{ 1, 1, 0, 0 }, .edges = &.{} },
    .holes = &.{},
};
