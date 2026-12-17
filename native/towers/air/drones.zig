//! Drones fly independently, while their parent's range and priority
//! control the set of candidates that their pursuit supplier can return.
const std = @import("std");
const model = @import("../../catalog/model.zig");
const enemy = @import("../../bloons/bloon.zig");
const World = @import("../../sim/world.zig").World;
const Vec = @import("../../core/track.zig").Vec;
const Target = model.Target;

const Idle = struct { low: u32, high: u32, return_after: u32 };

pub const Fleet = struct {
    unit: @import("../subtower.zig").Spec,
    start: []const Vec,
    end: []const Vec,
    count: u32,
    clearance: f32,
    end_radius: f32,
    delay: u32,
    ignore: u32,
    idle: Idle,

    pub fn validate(f: *const Fleet, d: *const @import("../../catalog/catalog.zig").Definition, temporary: bool) !void {
        try f.unit.validate(d);
        const cfg = f.unit.aircraft orelse return error.InvalidDrone;
        if (cfg.heli == null or cfg.heli.?.pursuit == null or f.unit.mode != .Pursuit or
            f.count == 0 or f.count > 16 or f.start.len < f.count or (f.end.len != 0 and f.end.len < f.count) or
            f.clearance <= 0 or (f.end_radius > 0) != temporary or f.idle.low == 0 or f.idle.high < f.idle.low or (f.unit.duration > 0) != temporary)
            return error.InvalidDrone;
    }

    // DroneSupport.UpdateDroneTargetTypes (104c300) and
    // DroneSwarm.SetTargetTypes (1162150) read different TargetType fields.
    pub fn mode(f: *const Fleet, parent: Target, i: usize) Target {
        if (f.unit.duration > 0) return switch (i % 4) {
            0, 1 => .Strong,
            2 => .First,
            else => .Last,
        };
        return switch (parent) {
            .DivideAndConquer => if (i % 2 == 0) .Strong else .First,
            .ZoneDefense => switch (i % 4) {
                0 => .First,
                1 => .Strong,
                2 => .Last,
                else => .Close,
            },
            else => .First,
        };
    }
};

pub const Swarm = struct {
    pub const base = 0x300000;
    fleet: *const Fleet,
    expires: u32,
    returning: bool = false,
    removed: u16 = 0,

    pub fn gone(self: Swarm, i: usize) bool {
        return self.removed & (@as(u16, 1) << @intCast(i)) != 0;
    }

    // DroneSwarm.Process (1161350) removes each returning aircraft
    // individually when its center crosses the parent's landing radius.
    pub fn recall(self: *Swarm, m: *@import("../../sim/match.zig").Match, owner: i64) bool {
        const t = m.tower(owner) orelse return true;
        const world = if (m.world) |*w| w else return true;
        if (!self.returning) m.dirty = true;
        self.returning = true;
        var active = false;
        for (world.data.weapons[0..world.data.firing]) |w| {
            if (w.owner != owner or w.air == model.none or w.slot < base) continue;
            const i = (w.slot - base) / 64;
            if (i >= self.fleet.count or self.gone(i)) continue;
            if (world.aircraft[w.air].pos.sub(t.pos).len2() < self.fleet.end_radius) {
                self.removed |= @as(u16, 1) << @intCast(i);
                m.dirty = true;
            } else active = true;
        }
        return !active;
    }
};
pub const Setup = struct { owner: i64, range: f32, radius: f32, clearance: f32, idle: Idle, returning: bool };

pub const Pilot = struct {
    aim: ?enemy.Aim = null,
    last_inside: ?Vec = null,
    ignore: u32 = 0,
    quiet: u32 = 0,
    outside: u32 = 0,
    reposition: u32 = 0,

    pub fn guide(p: *Pilot, world: *World, cfg: Setup, w: model.Weapon, pos: Vec, lead: f32, old: ?Vec) Vec {
        p.aim = null;
        if (cfg.returning) return w.pos;
        if (p.ignore != 0) {
            p.ignore -= 1;
            return old orelse pos;
        }
        const attack = world.attack(w.attack);
        p.aim = enemy.select(world, w, attack, null, null);
        if (p.aim) |aim| {
            const b = &world.bloons.items[world.indexOf(aim.id).?];
            p.quiet = 0;
            p.outside = 0;
            p.reposition = 0;
            const path = world.data.paths[b.path];
            const lookahead = @min(b.distance + lead + world.data.layers[b.layer].radius * 0.5, path.length);
            const cache = world.caches[b.path];
            const goal = if (world.cached) cache.sample(lookahead) else path.point(cache, lookahead);
            // PursuitSettingCustom.FinalTweakToPursuitDestination (11052d0).
            if (goal.sub(w.pos).len2() < cfg.range * cfg.range) p.last_inside = goal;
            return p.last_inside orelse b.pos;
        }
        p.quiet +|= 1;
        p.outside = if (pos.sub(w.pos).len2() > cfg.range * cfg.range) p.outside +| 1 else 0;
        p.reposition -|= 1;
        if (p.quiet < cfg.idle.return_after or (p.outside < cfg.idle.return_after and p.reposition > 0)) return old orelse pos;
        // DroneIdle.IdleMove (1049230) draws radius before direction.
        var point = old orelse pos;
        for (0..3) |_| {
            const r = cfg.radius + @as(f32, @floatCast(world.rng.double() * (cfg.range - cfg.radius)));
            const v = Vec.forward(@floatCast(world.rng.double() * 360)).scaled(r);
            const next = w.pos.add(.{ .x = @trunc(v.x * 100) / 100, .y = @trunc(v.y * 100) / 100 });
            if (@abs(next.x) > 150 or @abs(next.y) > 116) continue;
            for (world.aircraft, world.data.aircraft) |s, setup| {
                const drone = setup.drone orelse continue;
                if (drone.owner != cfg.owner) continue;
                if ((s.destination orelse s.pos).sub(next).len2() < cfg.clearance * cfg.clearance) break;
            } else {
                point = next;
                break;
            }
        }
        p.outside = 0;
        p.reposition = world.rng.between(cfg.idle.low, cfg.idle.high);
        return point;
    }
};
