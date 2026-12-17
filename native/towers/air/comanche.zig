//! ComancheDefence.Process (1039080), GetMeDaChoppas (1038660) and
//! GetPositionOnEdgeOfMapClosestToo (10388a0). Crossing a new threshold
//! recalls retreating aircraft and refreshes the duration for the whole group.
const std = @import("std");
const World = @import("../../sim/world.zig").World;
const Vec = @import("../../core/track.zig").Vec;
const none = @import("../../catalog/model.zig").none;
const graph = @import("../../catalog/catalog.zig");

pub const Config = struct {
    unit: @import("../subtower.zig").Spec,
    duration: u32,
    cooldown: u32,
    count: u32,
    immediate: bool,
    pub fn validate(c: *const Config, d: *const graph.Definition) !void {
        if (c.count != 3 or c.duration == 0 or c.cooldown < c.duration or c.unit.aircraft == null or c.unit.aircraft.?.heli == null)
            return error.InvalidReinforcement;
        try c.unit.validate(d);
    }
};
pub const base: u32 = 0x300000;
pub const State = struct {
    starts: [3]?Vec = .{ null, null, null },
    retreating: bool = false,
    level: u8 = 0,
    at: u32 = 0,

    pub fn configure(s: *State, c: *const Config, pos: Vec) void {
        if (c.immediate) {
            s.retreating = false;
            for (&s.starts) |*start| if (start.* == null) {
                start.* = pos;
            };
        }
    }
};

pub const Group = struct {
    config: *const Config,
    owner: i64,
    camo: bool,
    state: State,
    indices: [3]u32 = .{ none, none, none },

    fn edge(p: Vec) Vec {
        const dx = @abs(150 - @abs(p.x));
        const dy = @abs(116 - @abs(p.y));
        if (dy < dx) return .{ .x = p.x, .y = if (p.y > 0) 166 else -166 };
        return .{ .x = if (p.x > 0) 200 else -200, .y = p.y };
    }
    pub fn advance(g: *Group, w: *World) void {
        const s = &g.state;
        if (s.level < 3) {
            var best: f32 = std.math.inf(f32);
            var progress: f32 = 0;
            var pos = Vec{};
            for (w.bloons.items) |*b| {
                if (b.hp == 0 or b.invulnerable or !g.camo and !b.revealed and w.data.layers[b.layer].camo) continue;
                const path = w.data.paths[b.path];
                const left = path.remaining(b.distance);
                if (left >= best) continue;
                best = left;
                progress = path.progress(b.distance);
                pos = b.pos;
            }
            const desired: u8 = if (progress >= 0.75) 3 else if (progress >= 0.5) 2 else if (progress >= 0.25) 1 else 0;
            if (desired > s.level) {
                s.level = desired;
                s.at = w.clock;
                s.retreating = false;
                var live: u8 = 0;
                for (s.starts) |start| if (start != null) {
                    live += 1;
                };
                for (&s.starts) |*start| {
                    if (live >= desired) break;
                    if (start.* != null) continue;
                    start.* = edge(pos);
                    live += 1;
                }
                w.rebind = true;
            }
        }
        if (w.clock >= s.at +| g.config.duration) {
            if (!s.retreating) {
                s.retreating = true;
                for (s.starts) |start| if (start != null) {
                    w.rebind = true;
                };
            }
            for (&s.starts, g.indices) |*origin, idx| {
                if (idx == none or origin.* == null) continue;
                if (w.aircraft[idx].pos.sub(origin.*.?).len2() < 25) {
                    origin.* = null;
                    w.rebind = true;
                }
            }
        }
    }
};

// MoabShoveZone (106bc00, 106b8c0) is a single-target mutation. Mutating
// the speed of every bloon in a radius would also incorrectly stack helis.
pub const Shove = struct {
    radius: f32,
    moab: f32,
    bfb: f32,
    heavy: f32,
    small: u64,
    medium: u64,
    large: u64,
    exclude: u64,
    hidden: bool,

    pub fn apply(q: Shove, w: *World, slot: @import("../../catalog/model.zig").Weapon) bool {
        const pos = w.aircraft[slot.air].pos;
        var best: f32 = std.math.inf(f32);
        var selected: ?usize = null;
        for (w.bloons.items, 0..) |*b, i| {
            const l = w.data.layers[b.layer];
            if (b.hp == 0 or !l.moab or b.invulnerable or l.bad or l.tags & q.exclude != 0 or
                l.camo and !b.revealed and q.hidden and !slot.detects) continue;
            if (w.clock < b.shove_until and b.shove_owner != slot.owner) continue;
            const path = w.data.paths[b.path];
            const left = path.remaining(b.distance);
            if (left >= best or path.progress(b.distance) < 0.01) continue;
            const delta = b.pos.sub(pos);
            if (delta.len2() > (q.radius + l.radius) * (q.radius + l.radius)) continue;
            const d = Vec.forward(b.rotation);
            if (d.x * delta.x + d.y * delta.y > 0) continue;
            best = left;
            selected = i;
        }
        const b = &w.bloons.items[selected orelse return false];
        const tags = w.data.layers[b.layer].tags;
        b.shove_factor = if (tags & q.small != 0) q.moab else if (tags & q.medium != 0) q.bfb else if (tags & q.large != 0) q.heavy else return false;
        b.shove_owner = slot.owner;
        b.shove_until = w.clock +| 31;
        return true;
    }
};
