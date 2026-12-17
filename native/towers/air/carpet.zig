//! CarpetBombAbility (114d840–11504b0). The approach uses simulation
//! time. Projectile emission, delayed detonations and stun share the
//! ordinary projectile machinery.
const std = @import("std");
const World = @import("../../sim/world.zig").World;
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

// Math.FindIntersectionLineCircle (125dfe0) is called with the endpoints
// reversed. Use its outgoing root on the far side of the first point.
fn approach(start: Vec, end: Vec) Vec {
    const delta = start.sub(end);
    const a = delta.len2();
    const dot = end.x * delta.x + end.y * delta.y;
    const b = dot + dot;
    const root = @sqrt(b * b - (end.len2() - 350 * 350) * a * 4);
    return end.add(delta.scaled((-b + root) / (a + a)));
}

// Convert a bomber-local offset to simulation space. The height is the
// second component of each Unity vector. The third is forward displacement.
fn eject(v: [3]f32, angle: f32) Vec {
    return (Vec{ .x = v[0], .y = v[2] }).rotated(angle);
}

pub const Run = struct {
    owner: i64,
    slot: u32,
    spec: Spec,
    start: Vec,
    direction: Vec,
    angle: f32,
    spacing: f32,
    due: u32,
    interval: u32,
    exit: u32,
    dropped: u32 = 0,

    pub fn begin(w: *World, slot: u32, start: Vec, end: Vec, q: Spec) Run {
        const delta = end.sub(start);
        const distance = @sqrt(delta.len2());
        const direction = delta.scaled(1 / distance);
        const angle = direction.rotation();
        const step = direction.scaled(5);
        const first = q.offsets[0];
        const dz2 = first[1] * first[1];
        var pos = approach(start, end).add(eject(first, angle));
        const interval: u32 = @as(u32, @intFromFloat((q.delay / 10) * 60)) + 1;
        const gap: u32 = @as(u32, @intFromFloat((q.delay / 5) * 60)) + 1;
        var time = w.tick +| gap * @as(u32, @intCast(q.offsets.len)) +| @as(u32, @intFromFloat(q.delay * 3 * 60));
        // WaitForBomberToReachDropLocation (114fdd0) accepts ties in
        // rounded distance and releases on the first strictly larger value.
        var closest = std.math.inf(f32);
        while (true) {
            const dist = @ceil(@sqrt(pos.sub(start).len2() + dz2));
            if (dist > closest) break;
            closest = dist;
            pos = pos.add(step);
            time +|= 1;
        }
        const due = time +| @as(u32, @intFromFloat(q.delay * 0.5 * 60));
        const done = due +| interval * q.count;
        // WaitForPlanesToLeaveScreen compares to half the displacement.
        const center = delta.scaled(0.5);
        while (time < done or pos.sub(center).len2() + dz2 <= 350 * 350) {
            pos = pos.add(step);
            if (time == std.math.maxInt(u32)) break;
            time += 1;
        }
        return .{ .owner = w.data.weapons[slot].owner, .slot = slot, .spec = q, .start = start, .direction = direction, .angle = angle, .spacing = distance / @as(f32, @floatFromInt(q.count)), .interval = interval, .due = due, .exit = time };
    }

    pub fn advance(r: *Run, w: *World) !bool {
        if (w.tick >= r.due and r.dropped < r.spec.count) {
            const offset = r.spec.offsets[r.dropped % r.spec.offsets.len];
            const pos = r.start.add(r.direction.scaled(@as(f32, @floatFromInt(r.dropped)) * r.spacing)).sub(eject(offset, r.angle));
            try @import("../frost.zig").emit(w, r.slot, r.spec.attack, pos, 250 - offset[1]);
            w.fire_count += 1;
            r.dropped += 1;
            r.due +|= r.interval;
        }
        return w.tick >= r.exit;
    }
};
