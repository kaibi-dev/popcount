pub const Falcon = struct {
    const Vec = @import("../../core/track.zig").Vec;
    const model = @import("../model.zig");

    pub const Flight = struct { pos: Vec, reach: f32 };

    pub const Drop = struct {
        path: u32,
        point: Vec,
        middle: f32,
        end: f32,

        pub fn valid(d: Drop, paths: usize) bool {
            return d.path < paths and d.middle >= 0 and d.end >= d.middle;
        }
    };

    pub const Nest = struct {
        territory: []const Flight,
        home: Flight,
        selected: ?Drop,
        initial: State,

        pub fn contains(self: *const Nest, p: Vec) bool {
            for (self.territory) |spot| if (p.sub(spot.pos).len2() <= spot.reach * spot.reach) return true;
            return false;
        }
    };

    pub const Rules = struct {
        offset: f32 = 0,
        adjacent: bool = false,
        speed: f32,
        pursue: f32,
        heavy: f32,
        snap: f32,
        idle_min: u32,
        idle_max: u32,
        interval: u32,
        chain: f32,
        penalties: [6]u32,

        pub fn cost(self: Rules, m: model.Layer) f32 {
            const penalty = switch (m.kind) {
                .Lead => self.penalties[0],
                .Ceramic => self.penalties[1],
                .Moab => self.penalties[2],
                .Bfb => self.penalties[3],
                .Zomg => self.penalties[4],
                .Ddt => self.penalties[5],
                else => 0,
            };
            return 1 + @as(f32, @floatFromInt(penalty));
        }
    };

    pub const State = struct {
        pos: Vec,
        hover: bool = true,
        target: u32 = 0,
        cooldown: u32 = 0,
        next_idle: u32 = 0,
        grapple: u32 = 0,
        roam: ?Vec = null,
        drop: ?Drop = null,
        carried: []const u32 = &.{},
    };
};

pub const Shark = struct {
    const Bloon = @import("bloon.zig").Bloon;
    const Vec = @import("../../core/track.zig").Vec;
    const model = @import("../model.zig");
    const std = @import("std");

    pub const Rules = struct {
        layer: u32,
        promoted: u32 = 0,
        max_rbe: u64,
        scale: f32,
        max_time: f32,
        dps: f32,
        percent: f32,
        speed: f32,
        detach: u32,
        latch_age: u32,
        rate: u32,
        interval: u32,
        post: u32,
        thrash: u32,

        pub fn pulls(self: Rules, m: model.Layer) bool {
            return m.number <= self.layer and !m.unpullable and (!m.rock or self.percent > 0) and
                m.below + m.hp < self.max_rbe;
        }

        pub fn duration(self: Rules, m: model.Layer, hp: u32) f32 {
            var t: f32 = undefined;
            if (!m.moab) {
                const extra: f32 = if (m.lead) 2 else 0;
                t = (@sqrt(m.leak) + 1 + extra) * 0.25 * self.scale;
            } else {
                t = if (self.dps == 0) self.max_time else @as(f32, @floatFromInt(hp)) / self.dps;
                if (self.percent > 0) t = @min(t, @as(f32, @floatFromInt(m.hp)) * self.percent);
                if (self.percent == 0 or !m.bad) t = @min(t, self.max_time);
            }
            return std.math.clamp(t, 1, 30);
        }
    };

    pub const Drag = struct {
        wave: u32 = 0,
        bite: u32,
        origin: Vec,
        destination: Vec,
        started: u32,
        ends: u32,
        next: u32,
        victim: u32 = 0,
        layer: u32,

        pub fn matches(self: Drag, b: Bloon) bool {
            return b.id == self.victim and b.layer == self.layer and b.hp > 0 and !b.invulnerable;
        }
    };
};

pub const Handler = struct {
    const deploy = @import("deployments.zig").Deployment;

    pub const Model = struct {
        path: u32,
        tier: u32,
        power: u32,
        maximum: u32,
        count: u32,
        rate: f32,
        pierce: f32,
        damage: f32,
        speed: f32,
        stun: f32,
        knockback: f32,
        enabled: bool,
    };

    pub const Config = struct {
        layouts: [2]?deploy.Layout,
        reach: f32,
        pets: []const Model,
        large: u64,
        excluded: []const u32,

        pub fn validate(c: *const Config, weapons: usize, areas: usize) !void {
            if (c.pets.len > weapons or c.pets.len > 2) return error.InvalidHandler;
            var seen: [3]bool = @splat(false);
            for (c.pets) |p| {
                if (p.path >= 3 or seen[p.path] or p.tier == 0 or p.tier > 5 or p.maximum < p.power or p.maximum > 65535) return error.InvalidHandler;
                seen[p.path] = true;
            }
            for (c.layouts) |q| if (q) |layout| try layout.validate(areas);
        }

        pub fn spec(c: *const Config, path: u32) ?*const Model {
            for (c.pets) |*p| if (p.path == path) return p;
            return null;
        }
    };
};
