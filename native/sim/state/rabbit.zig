const Vec = @import("../../core/track.zig").Vec;
const World = @import("../world.zig").World;
const model = @import("../../catalog/model.zig");

pub const State = struct {
    id: i64,
    slot: u32,
    pos: Vec,
    previous: Vec,
    home: Vec,
    min: f32,
    max: f32,
    idle: u32,
    return_at: u32 = model.none,
    retreat_at: u32 = model.none,
    next: u32 = 0,

    pub fn jump(w: *World, center: Vec, min: f32, max: f32, fallback: Vec) Vec {
        if (min < 0 or max <= min or max > 1.0e6) return fallback;
        for (0..100) |_| {
            const radius = w.rng.between(@intFromFloat(min), @intFromFloat(max));
            const off = Vec{ .y = @floatFromInt(radius) };
            const point = center.add(off.rotated(@floatCast(w.rng.double() * 360)));
            if (@abs(point.x) <= 150 and @abs(point.y) <= 116) return point;
        }
        return fallback;
    }

    // TargetWererabbit.Process (11335d0), GetTarget (1132e30).
    pub fn update(r: *State, w: *World, part: *model.Weapon) bool {
        if (w.clock >= r.retreat_at) {
            const reach = w.attack(part.attack).reach;
            r.pos = jump(w, r.pos, reach * 0.4, reach * 0.9, r.previous);
            r.retreat_at = model.none;
            r.return_at = w.clock +| r.idle;
        }
        if (w.clock >= r.return_at) {
            r.pos = jump(w, r.home, r.min, r.max, r.home);
            r.return_at = model.none;
        }
        part.pos = r.pos;
        part.height = w.data.terrain.elevation(r.pos);
        return w.clock >= r.next;
    }
    pub fn strike(r: *State, w: *const World, pos: Vec, period: u32) void {
        r.previous = r.pos;
        r.pos = pos;
        r.retreat_at = w.clock +| period;
        r.next = r.retreat_at +| period;
        r.return_at = w.clock +| r.idle;
    }
};
