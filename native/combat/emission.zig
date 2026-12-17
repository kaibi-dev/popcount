//! Shared vector generation for weapon volleys and secondary projectiles.
const std = @import("std");
const model = @import("../catalog/model.zig");
const track = @import("../core/track.zig");
const Vec = track.Vec;
const Stream = @import("../core/random.zig").Stream;

pub const Roll = struct {
    pos: Vec = .{},
    angle: f32 = 0,
    // A burst overrides the spread for this emission only.
    burst_angle: ?f32 = null,
    jitter: f32 = 0,
    speed: f32 = 1,
    turn: i8 = 0,
};

pub fn variations(rng: *Stream, a: *const model.Attack, burst_angle: ?f32, out: []Roll) void {
    const s = a.get(.spread) orelse return;
    if (s.arc) {
        _ = rng.next();
        _ = rng.next();
    }
    for (out) |*roll| {
        roll.* = .{ .burst_angle = burst_angle };
        if (s.plain) continue;
        if (!s.arc) {
            const dir = Vec.forward(rng.single() * 360);
            roll.pos = dir.scaled(rng.single() * s.start);
            if (s.eject != 0) {
                const radius: f32 = @floatCast(rng.double() * s.eject);
                const offset = Vec.forward(@floatCast(rng.double() * 360));
                roll.pos = roll.pos.add(offset.scaled(radius));
            }
        }
        if (a.has(.curvy)) roll.turn = if (rng.next() & 1 == 0) 1 else -1;
        roll.angle = rng.single() * (burst_angle orelse s.angle);
        if (s.speed) |range| {
            roll.speed = range[0] + @as(f32, @floatCast(rng.double() * (range[1] - range[0])));
        }
    }
    // Offset.ProjectilesCreated runs after all other emission draws.
    if (s.jitter) |width| {
        for (out) |*roll| {
            const step = @as(f32, @floatFromInt(rng.between(0, 1000))) * width / 1000;
            roll.jitter = (step - width * 0.5) + s.offset;
        }
    }
}

// ParallelEmission.Emit (f3a170) constructs a starting offset and an
// indexed offset separately. Both include the perpendicular displacement.
// Preserve the two degree rotations and the order of binary32 operations.
pub fn parallelOffset(dir: Vec, spread: [3]f32, count: u32, index: u32) Vec {
    if (count < 2) return .{};
    const lateral = dir.rotated(-270);
    const along = (Vec{ .x = lateral.y, .y = -lateral.x }).scaled(spread[2]);
    const length = spread[1] * @as(f32, @floatFromInt(count - 1));
    const start = lateral.scaled(length).scaled(0.5).add(along);
    const step = lateral.rotated(-180).scaled(spread[1]);
    return start.add(step.scaled(@floatFromInt(index)).add(along));
}

pub fn arcAngle(a: *const model.Attack, angle: f32, index: u32) f32 {
    // OnGetDirection (f2c1d0) runs before ArcEmission.GetDirection
    // (f27180). Both apply an indexed turn, in this order in f32.
    const i: f32 = @floatFromInt(index);
    // The first addss in f2c1d0 adds the start to the parent bearing.
    // Grouping the index with the bearing first loses a bit on some fans.
    const base = if (a.get(.projectile_fan)) |fan| i * fan[1] + (angle + fan[0]) else angle;
    return base - a.offset + a.rotation_offset + i * a.arc_step;
}

pub fn direction(a: *const model.Attack, roll: Roll, angle: f32, index: u32) Vec {
    var facing = arcAngle(a, angle, index);
    if (a.get(.spread)) |s| facing = facing + roll.angle - (roll.burst_angle orelse s.angle) * 0.5;
    var v = Vec.forward(facing);
    if (roll.jitter != 0) v = v.rotated(roll.jitter);
    return v;
}
