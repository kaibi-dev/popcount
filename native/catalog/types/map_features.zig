pub const Actor = struct {
    pub const Tracking = struct {
        maxTargetRange: f32,
        rotation: f32,
        minimumSpeed: f32,
        maximumSpeed: f32,
        acceleration: f32,
        accelerateInAngle: f32,
        startDeceleratingIfAngleGreaterThan: f32,
        orbitSpeed: f32,
        orbitDistance: f32,
        orbitTolerance: f32,
        searchDelay: u32,
        exclude: u64,
    };

    pub const Upgrade = struct { payload: u32, cost: u32 };

    pub const Spec = struct {
        payload: u32,
        interval: u32,
        offset: [3]f32,
        tracking: ?Tracking = null,
        hook: ?@import("weapons.zig").Grapple.Spec = null,
        reload: u32 = 0,
        upgrades: []const Upgrade = &.{},

        pub fn validate(q: Spec, n: usize) !void {
            if (q.payload >= n or q.interval == 0) return error.InvalidMapTower;
            if (q.hook) |h| {
                if (q.reload == 0) return error.InvalidMapTower;
                try h.validate(n);
            }
            if (q.tracking) |s| {
                if (s.maximumSpeed <= 0 or s.minimumSpeed < 0 or s.maximumSpeed < s.minimumSpeed or
                    s.rotation <= 0 or s.orbitDistance <= 0 or s.orbitSpeed <= 0 or s.orbitSpeed > 360)
                    return error.InvalidMapTower;
            }
            for (q.upgrades) |u| if (u.payload >= n or u.cost == 0) return error.InvalidMapUpgrade;
        }
    };
};

pub const Controls = struct {
    const Text = []const u8;

    pub const Control = struct {
        id: i64,
        name: Text,
        areaName: Text = "",
        x: f32,
        y: f32,
        kind: enum { click, sequence, gizmo, projectile },
        price: u32,
        canUse: bool,
        offlineOnly: bool,
        cooldown: u32 = 0,
    };
};

pub const Fire = struct {
    pub const Spec = struct {
        attack: u32,
        position: [3]f32,
        direction: f32 = 0,
        targeted: bool = false,
        delay: u32 = 0,
        roundDamage: u32 = 0,
    };
};

pub const Gizmos = struct {
    const none = @import("../model.zig").none;

    pub const Spec = struct {
        control: u32,
        kind: enum { motor, core, sender, controller, statue },
        increment: u32 = 0,
        roundCost: u32 = 0,
        tier: u32 = 1,
        speed: f32 = 1,
        shot: u32 = none,
        duration: u32 = 0,
        enabled: []const u32 = &.{},
        disabled: []const u32 = &.{},

        pub fn validate(q: Spec, spec: *const @import("maps.zig").Spec, lanes: usize) !void {
            if (q.control >= spec.controls.len or spec.controls[q.control].kind != .gizmo or q.tier == 0 or q.speed <= 0) return error.InvalidGizmo;
            if (q.kind == .sender and q.shot >= spec.shots.len) return error.InvalidGizmo;
            if ((q.kind == .core or q.kind == .motor) and q.duration == 0) return error.InvalidGizmo;
            for (q.enabled) |lane| if (lane >= lanes) return error.InvalidGizmo;
            for (q.disabled) |lane| if (lane >= lanes) return error.InvalidGizmo;
        }
    };
};

pub const Towers = struct {
    const track = @import("../../core/track.zig");
    const actor = Actor;
    const Vec = track.Vec;

    pub const Chip = struct { position: [2]f32, radius: f32, required: u32 };

    pub const Crypt = struct { graves: [4]u32, cells: [6]u32 };

    pub const Spec = struct {
        shop: u32,
        position: [2]f32,
        reverse: [2]f32,
        delay: u32,
        angle: f32,
        blocked: bool,
        reach: f32,
        offsets: []const Vec = &.{},
        chip: ?Chip = null,
        crypt: ?Crypt = null,
        device: ?actor.Spec = null,

        pub fn validate(q: *const Spec, d: *const @import("../catalog.zig").Definition) !void {
            if (q.shop >= d.shop.len or d.shop[q.shop].available or d.shop[q.shop].category != 64 or q.delay > 100000 or q.offsets.len > 4096) return error.InvalidMapTower;
            if (q.chip) |c| if (c.required == 0 or c.radius <= 0 or q.offsets.len == 0) return error.InvalidMapChip;
            if (q.crypt) |g| {
                for (g.graves) |i| if (i >= d.maps.regions.len) return error.InvalidGrave;
                for (g.cells) |i| if (i >= d.maps.regions.len) return error.InvalidGrave;
            }
            if (q.device) |*s| try s.validate(d.setup.attacks.len);
        }
    };
};

pub const Motion = struct {
    const track = @import("../../core/track.zig");
    const Vec = track.Vec;

    pub const step: f32 = 1.0 / 60.0;

    pub const Key = struct { time: f32, value: f32, inSlope: f32, outSlope: f32 };

    pub const Spec = struct {
        regions: []const u32,
        // RotateAreaAction
        pivot: [2]f32 = .{ 0, 0 },
        rotation: f32 = 0,
        duration: f32 = 0,
        // MovingPlatformAction
        order: []const u32 = &.{},
        times: []const f32 = &.{},
        initial: u32 = 0,
        x: []const Key = &.{},
        z: []const Key = &.{},
        yaw: []const Key = &.{},

        pub fn validate(q: Spec, count: usize) !void {
            if (q.regions.len == 0 or q.regions.len > count) return error.InvalidPlatform;
            for (q.regions) |id| if (id >= count) return error.InvalidPlatform;
            if (q.duration != 0) {
                if (q.duration < step or q.duration > 60 or @abs(q.rotation) > 3600) return error.InvalidPlatform;
                return;
            }
            if (q.initial >= q.times.len or q.order.len == 0) return error.InvalidPlatform;
            for (q.times) |v| if (v < 0 or v > 300) return error.InvalidPlatform;
            for (q.order) |id| if (id >= q.times.len) return error.InvalidPlatform;
            for ([_][]const Key{ q.x, q.z, q.yaw }) |curve| {
                if (curve.len > 4096) return error.InvalidPlatform;
                if (curve.len == 0) continue;
                for (curve[1..], curve[0 .. curve.len - 1]) |b, a| if (a.time >= b.time) return error.InvalidPlatform;
            }
        }

        pub fn pose(q: Spec, t: f32) Pose {
            return .{ .pivot = .{ .x = evaluate(q.x, t), .y = -evaluate(q.z, t) }, .angle = evaluate(q.yaw, t) };
        }
    };

    // MovingPlatformAction.MoveSimAreas (27219645, 12c7840) samples
    // AnimationCurve.Evaluate twice per step. Match the Sanctuary capture
    // with a cubic in elapsed seconds. Normalizing time or combining the
    // reciprocal factors changes f32 rounding across successive rotations.
    pub fn evaluate(keys: []const Key, t: f32) f32 {
        if (keys.len == 0) return 0;
        if (t <= keys[0].time) return keys[0].value;
        for (keys[1..], keys[0 .. keys.len - 1]) |b, a| {
            if (t > b.time) continue;
            if (t == b.time) return b.value;
            const span = b.time - a.time;
            const dt = t - a.time;
            const dy = b.value - a.value;
            const left = a.outSlope * span;
            const right = b.inSlope * span;
            const inv = 1 / span;
            const cubic = (left + right - dy - dy) * (1 / (span * span)) * inv;
            const quadratic = (3 * dy - left - left - right) * inv * inv;
            return ((cubic * dt + quadratic) * dt + a.outSlope) * dt + a.value;
        }
        return keys[keys.len - 1].value;
    }

    pub const Pose = struct { pivot: Vec, angle: f32 };
};

test "Sanctuary platform samples keep single precision across uneven key spans" {
    const keys = [_]Motion.Key{
        .{ .time = 2.0166667, .value = -79.25008, .inSlope = -28.810858, .outSlope = -28.810858 },
        .{ .time = 3, .value = -101.7598, .inSlope = -22.541311, .outSlope = -22.541311 },
        .{ .time = 4.016667, .value = -124.3327, .inSlope = 0, .outSlope = 0 },
    };
    try @import("std").testing.expectEqual(@as(f32, -100.64529), Motion.evaluate(&keys, 2.95));
    try @import("std").testing.expectEqual(keys[1].value, Motion.evaluate(&keys, 3));
    try @import("std").testing.expectEqual(@as(f32, -124.320755), Motion.evaluate(&keys, 4));
}
