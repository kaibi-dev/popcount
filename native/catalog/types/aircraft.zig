pub const Carpet = struct {
    const Vec = @import("../../core/track.zig").Vec;

    pub const Spec = struct {
        attack: u32,
        count: u32,
        minimum: f32,
        delay: f32,
        offsets: []const [3]f32,

        pub fn valid(s: Spec, attacks: usize) bool {
            return s.attack < attacks and s.count > 0 and s.count <= 128 and s.delay > 0 and s.delay <= 30 and
                s.offsets.len > 0 and s.offsets.len <= 64 and s.minimum > 0;
        }
        pub fn accepts(s: Spec, start: Vec, end: Vec) bool {
            for ([_]Vec{ start, end }) |p| if (!(@abs(p.x) <= 150 and @abs(p.y) <= 116)) return false;
            return end.sub(start).len2() >= s.minimum * s.minimum;
        }
    };
};

pub const Comanche = struct {
    const graph = @import("../catalog.zig");

    pub const Config = struct {
        unit: @import("deployments.zig").Subtower.Spec,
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
    };
};

pub const Drones = struct {
    const model = @import("../model.zig");
    const Target = model.Target;
    const Vec = @import("../../core/track.zig").Vec;
    const enemy = @import("bloon.zig");

    pub const Idle = struct { low: u32, high: u32, return_after: u32 };

    pub const Fleet = struct {
        unit: @import("deployments.zig").Subtower.Spec,
        start: []const Vec,
        end: []const Vec,
        count: u32,
        clearance: f32,
        end_radius: f32,
        delay: u32,
        ignore: u32,
        idle: Idle,

        pub fn validate(f: *const Fleet, d: *const @import("../catalog.zig").Definition, temporary: bool) !void {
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

    pub const Setup = struct { owner: i64, range: f32, radius: f32, clearance: f32, idle: Idle, returning: bool };

    pub const Pilot = struct {
        aim: ?enemy.Aim = null,
        last_inside: ?Vec = null,
        ignore: u32 = 0,
        quiet: u32 = 0,
        outside: u32 = 0,
        reposition: u32 = 0,
        idle_frames: u32 = 0,
        has_target: bool = false,
        swarm: bool = false,
        formation_size: usize = 0,
        ordinal: u5 = 0,
        entered: [32]u32 = @splat(0),
        range_scale: f32 = 1,
        moving: bool = false,
        before: @import("../../core/track.zig").Vec = .{},
    };
};

pub const Hover = struct {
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
    };

    pub const State = struct {
        speed: f32 = 0,
        boost: f32 = 0,
        remaining: u32 = 0,
        cooldown: u32 = 0,
        charged: u32 = 0,
    };
};

pub const Jet = struct {
    const Vec = @import("../../core/track.zig").Vec;

    pub const Duplicate = struct { interval: u32, count: u32, angle: f32 };

    pub const Config = struct {
        force: f32,
        end: f32,
        slow: f32,
        minimum: f32,
        idle: f32,
        decay: f32,
        lead: f32,
        up: u32,
        down: u32,
        jump: f32,

        pub fn valid(q: Config) bool {
            return q.force > 0 and q.end > 0 and q.slow > 0 and q.jump > 0 and
                q.minimum >= 0 and q.minimum <= 1 and q.decay >= 0 and q.decay <= 1;
        }
    };

    pub const Setup = struct {
        config: Config,
        range: f32,
        pursuit: bool = false,
        alternate: bool = false,
        boost: bool = false,
    };

    pub const Jump = struct {
        point: Vec,
        lift: u32,
        land: ?u32 = null,
    };

    // BuffTowerSellValueInRadius.Calculate (102ef70) sums purchase worth,
    // regardless of the resale percentage applied when an ally is sold.
    pub const Workshop = struct {
        bases: u64,
        rules: []const Rule,
        pierce: f32,
        discount: f32,
        speed: f32,
        stacks: ?struct { threshold: f32, cap: u32, rate: f32, speed: f32, discount: f32 } = null,

        pub const Rule = struct {
            bases: u64,
            tiers: ?[3][2]u32 = null,
            highest: ?[2]u32 = null,
        };

        pub fn applies(q: Workshop, shop: u32, tiers: [3]u32) bool {
            const bit = @as(u64, 1) << @intCast(shop);
            if (bit & q.bases == 0) return false;
            for (q.rules) |r| {
                if (r.bases & bit == 0) continue;
                if (r.highest) |limit| {
                    const highest = @max(tiers[0], tiers[1], tiers[2]);
                    if (highest < limit[0] or highest > limit[1]) return false;
                }
                if (r.tiers) |bounds| for (tiers, bounds) |i, limit| {
                    if (i < limit[0] or i > limit[1]) return false;
                };
            }
            return true;
        }
    };
};

pub const Wingmonkey = struct {
    const Vec = @import("../../core/track.zig").Vec;
    const model = @import("../model.zig");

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

    pub const Pilot = struct {
        target: u32 = 0,
        last_position: ?Vec = null,
        flyover: ?Vec = null,
        recheck: bool = false,
        timer: f32 = 0,
        random_angle: f32 = 0,
        bank: f32 = 0,
    };
};
