//! CrossTheStreamsSimBehavior.Process (124bc90). A single simulation clock
//! drives all crossing pairs. The second beam doesn't receive a second hit.
const track = @import("../core/track.zig");
const Vec = track.Vec;
const World = @import("../sim/world.zig").World;
const Emission = @import("projectile.zig").Emission;

pub const Spec = struct {
    attack: u32,
    interval: u32,
    offset: f32,
    jitter: f32,

    pub fn advance(s: Spec, world: *World) !void {
        if (world.clock % s.interval != 0) return;
        const weapons = world.data.weapons[0..world.data.firing];
        for (weapons, 0..) |*a, i| {
            if (!a.stream) continue;
            const first = Segment.get(world, s, i) orelse continue;
            for (weapons[i + 1 ..], i + 1..) |*b, j| {
                if (!b.stream or a.owner == b.owner) continue;
                const second = Segment.get(world, s, j) orelse continue;
                var pos = first.crossing(second) orelse continue;
                if (s.jitter > 0) {
                    const distance: f32 = @floatCast(world.rng.double() * s.jitter);
                    const angle: f32 = @floatCast(world.rng.double() * 360);
                    pos = pos.add(Vec.forward(angle).scaled(distance));
                }
                const shot = Emission{ .weapon = @intCast(i), .attack = s.attack, .pos = pos, .height = world.data.terrain.elevation(pos) };
                try shot.release(world);
                try world.flush();
            }
        }
    }
};

const Segment = struct {
    from: Vec,
    delta: Vec,

    // GetLineStartAndEndPoints (124b610) uses the growing beam magnitude
    // for Plasma Accelerator and a fixed ray for Ray of Doom.
    fn get(world: *const World, s: Spec, i: usize) ?Segment {
        const w = &world.data.weapons[i];
        const attack = world.attack(w.attack);
        const line = attack.line orelse return null;
        const length = (if (line.to_target) world.cycles[i].beam.magnitude else @as(f32, 400)) + s.offset;
        if (length <= 0) return null;
        const dir = Vec.forward(world.controls[w.control].angle);
        const from = w.pos.add(@import("../towers/weapon.zig").ejectOffset(dir, attack.eject));
        var delta = dir.scaled(length);
        if (world.data.terrain.intersect(from, from.add(delta), w.height + attack.eject[2])) |hit| delta = delta.scaled(hit.time);
        return .{ .from = from, .delta = delta };
    }

    fn crossing(a: Segment, b: Segment) ?Vec {
        const det = a.delta.cross(b.delta);
        if (det == 0) return null;
        const diff = b.from.sub(a.from);
        const t = diff.cross(b.delta) / det;
        const u = diff.cross(a.delta) / det;
        if (t < 0 or t > 1 or u < 0 or u > 1) return null;
        return a.from.add(a.delta.scaled(t));
    }
};
