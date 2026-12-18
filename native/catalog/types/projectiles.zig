pub const Lightning = struct {
    pub const Rule = struct {
        splits: u32,
        reach: f32,
        delay: u32,
        last: bool,
    };

    pub const Snapshot = struct {
        root: u32,
        wait: u32,
        reserved: []const u32,
    };
};

pub const Beam = struct {
    pub const Line = struct {
        to_target: bool,
        tower_rotation: bool = false,
        speed: f32,
        from_target: f32,
        through: bool,
        shared: bool,
        first: u32,
        end: u32,
    };

    pub const State = struct {
        magnitude: f32 = -1,
        target_magnitude: f32 = -1,

        pub fn advance(self: *State, speed: f32) void {
            const goal = self.target_magnitude;
            if (speed == 0 or goal < 0) return;
            if (goal > self.magnitude) {
                self.magnitude = @min(goal, self.magnitude + speed);
            } else {
                self.magnitude = @max(goal, self.magnitude - speed);
            }
        }
    };
};

pub const Missile = struct {
    pub const Spec = struct {
        payload: u32,
        delay: u32,
        spread: f32,
        area: ?struct { interval: u32, count: u32 } = null,
        charge: ?struct { duration: u32, threshold: u32, cap: u32, speed: f32 } = null,

        pub fn valid(q: Spec, attacks: usize) bool {
            if (q.payload >= attacks or q.spread < 0 or (q.charge == null) == (q.area == null)) return false;
            if (q.area) |area| return area.interval > 0 and area.count > 0;
            return q.delay != 0 and q.charge.?.speed > 0;
        }
    };

    pub const State = struct {
        started: u32 = 0,
        since: u32 = 0,
        emitted: u32 = 0,
        health: u32 = 0,
    };
};

pub const Orbit = struct {
    pub const Config = struct { count: u32, radius: f32, pierce: f32, projectile: []const u8 = "" };
};

pub const Seeking = struct {
    const Vec = @import("../../core/track.zig").Vec;

    pub const Bracket = struct { path: u32, distance: f32, off_track: bool = false };

    pub fn offset(axis: Vec, circle: [3]f32) Vec {
        return .{ .x = axis.y * circle[0] + axis.x * circle[1], .y = axis.y * circle[1] - axis.x * circle[0] };
    }
};

pub const Streams = struct {
    pub const Spec = struct {
        attack: u32,
        interval: u32,
        offset: f32,
        jitter: f32,
    };
};

pub const Weapon = struct {
    const bloon = @import("bloon.zig");

    pub const Signal = struct { tick: u32, aim: bloon.Aim };
};
