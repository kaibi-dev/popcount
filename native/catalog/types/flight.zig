const Vec = @import("../../core/track.zig").Vec;

pub const Pursuit = struct {
    minimum: f32,
    maximum: f32,
    acceleration: f32,
    @"align": f32,
    brake: f32,
    duration: u32,
};

pub const Seek = struct {
    distance: f32,
    lifetime_range: bool = false,
    retarget: bool = true,
    always: bool = false,
    max_angle: f32 = 360,
    turn: f32 = 360,
    turn_time: f32 = 0,
    expire: bool = false,
    pursuit: ?Pursuit = null,
    delay: u32 = 0,
};

pub const Arrival = struct {
    above: bool = false,
    samples: []const f32,
    heights: []const f32 = &.{},
    collide: bool,
    time: f32,
    speed: f32,
    expire: bool,
    follow: bool,
    rotate: bool,

    pub fn progress(self: Arrival, fraction: f32) f32 {
        return interpolate(self.samples, fraction);
    }

    pub fn interpolate(samples: []const f32, fraction: f32) f32 {
        const last = samples.len - 1;
        if (fraction <= 0) return samples[0];
        if (fraction >= 1) return samples[last];
        const position = @as(f32, @floatFromInt(last)) * fraction;
        const i: usize = @intFromFloat(position);
        if (i >= last) return samples[last];
        const t = position - @as(f32, @floatFromInt(i));
        return samples[i] + (samples[i + 1] - samples[i]) * t;
    }

    pub fn duration(self: Arrival, diff: Vec, dz: f32) f32 {
        return if (self.speed > 0) @sqrt(diff.len2() + dz * dz) / self.speed else self.time;
    }
};

pub const Polyline = struct {
    points: []const [2]f32,
    marks: []const f32,

    pub fn valid(self: Polyline) bool {
        return self.points.len >= 2 and self.points.len == self.marks.len and self.length() > 0;
    }
    pub fn length(self: Polyline) f32 {
        return self.marks[self.marks.len - 1];
    }

    pub fn point(self: Polyline, distance: f32) ?Vec {
        if (distance > self.length()) return null;
        if (distance == self.length()) {
            const p = self.points[self.points.len - 1];
            return .{ .x = p[0], .y = p[1] };
        }
        var lo: usize = 0;
        var hi = self.marks.len - 1;
        while (hi - lo > 1) {
            const mid = (lo + hi) / 2;
            if (self.marks[mid] <= distance) lo = mid else hi = mid;
        }
        const start = Vec{ .x = self.points[lo][0], .y = self.points[lo][1] };
        const delta = (Vec{ .x = self.points[hi][0], .y = self.points[hi][1] }).sub(start);
        const d = @sqrt(delta.len2());
        if (d == 0) return start;
        return start.add(delta.scaled((distance - self.marks[lo]) / d));
    }
};

pub const Curve = struct {
    path: Polyline,
    ease: ?Polyline = null,
    exit_step: f32 = 0,

    pub fn at(self: Curve, distance: f32) ?Vec {
        if (self.ease) |ease| {
            const p = ease.point(distance) orelse return null;
            // FollowPath.ProcessFrame (fe3810) calls IPath.FindPathMax
            // (12a9380) for the easing denominator. Distance along the
            // easing curve controls time, while its X coordinate controls
            // progress along the projectile path, including the return.
            var peak: f32 = 0;
            for (ease.points) |sample| peak = @max(peak, sample[0]);
            if (peak == 0) return null;
            return self.path.point((p.x / peak) * self.path.length());
        }
        return self.path.point(distance);
    }
};

pub const Bounce = struct {
    nearest: bool = true,
    distance: f32,
    minimum: f32,
    limit: u32,
    delay: u32,
    expire: bool,
};

pub const Pool = struct { age: u32, extra: u32, radius: f32, pierce: f32 };

pub const Fall = struct { duration: f32, offset: f32, expire: bool };

pub const Rail = struct {
    path: u32,
    distance: f32,
    offset: Vec,
    dz: f32,
    reverse: bool,
};

// Target.GetPosition (d063e0) returns the copied position when the object
// is destroyed. BaseEmit (f2dd80) still reads the object's current model.
// A pooled replacement has a new ID but the same object reference.
pub const EmissionTarget = struct {
    id: u32 = 0,
    slot: ?u32 = null,
    last_z: f32 = 0,
    offset: f32 = 0,

    pub fn recycle(self: *EmissionTarget, reuse: []const u32, pool_size: u32) void {
        const slot = self.slot orelse return;
        const next = if (slot < reuse.len) reuse[slot] else slot;
        self.slot = if (next < pool_size) next else null;
    }
};

pub const Motion = struct {
    deployment_rotation: f32 = 0,
    emission_target: EmissionTarget = .{},
    spirit: ?@import("heroes.zig").Corvus.Follower = null,
    hook: ?@import("weapons.zig").Grapple.State = null,
    sky_hit: bool = false,
    rod_ready: u32 = 0,
    shards: bool = false,
    winter_bonus: u32 = 0,
    pierce_grant: bool = false,
    rail: ?Rail = null,
    carried: u32 = 0,
    ally: i64 = 0,
    choice: u8 = 0,
    mine_until: u32 = 0,
    trap_load: f32 = 0,
    trap_cash: f32 = 0,
    size_base: ?f32 = null,
    damage_base: ?f32 = null,
    force_pool: bool = false,
    ground: ?f32 = null,
    descent: f32 = 0,
    crit_chance: f32 = 0,
    rolled: ?bool = null,
    offset: Vec = .{},
    search_at: u32 = 5,
    velocity: f32 = 0,
    accelerating: bool = false,
    turn_speed: ?f32 = null,
    traveled: f32 = 0,
    end: Vec = .{},
    start_z: f32 = 0,
    end_z: f32 = 0,
    duration: f32 = 0,
    landed: bool = false,
    reduction: u32 = 0,
    missile: @import("projectiles.zig").Missile.State = .{},
    bonus_damage: u32 = 0,
    shard: ?u6 = null,
    last_contact: u32 = 0,
    bounces: u32 = 0,
    bounce_due: ?u32 = null,
    allow_first: bool = false,
    bend: f32 = 0,
    turn_sign: i8 = 0,
};
