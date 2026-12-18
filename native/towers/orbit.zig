//! Orbit owns a ring of noncolliding projectiles. The separate
//! OrbitDamage weapon handles damage on its own reload clock.
const World = @import("../sim/world.zig").World;
const Vec = @import("../core/track.zig").Vec;
const seeking = @import("../combat/seeking.zig");
const model = @import("../catalog/model.zig");

pub const Config = @import("../catalog/types/projectiles.zig").Orbit.Config;

pub const State = struct {
    angle: f32 = 0,
    speed: f32 = 3,

    fn nearby(world: *const World, center: Vec) bool {
        const search = seeking.Search{ .origin = center, .range = 40, .limit = 42, .nearest = false };
        var order = world.factory.order(world.targets.count orelse world.bloons.items.len);
        while (order.next()) |i| {
            const b = &world.bloons.items[i];
            if (b.hp == 0 or b.invulnerable) continue;
            const d = @import("../bloons/geometry.zig").center(b, world).sub(center).len2();
            if (world.cached and !seeking.inBlimpQuery(d, search.range)) continue;
            if (search.contains(d, b.pos, world.collisionAxis(b.layer).*, world.data.layers[b.layer].circles)) return true;
        }
        return false;
    }

    fn point(self: State, center: Vec, spec: Config, index: u32) Vec {
        const step = 360 / @as(f32, @floatFromInt(spec.count));
        return center.add(Vec.forward(self.angle + step * @as(f32, @floatFromInt(index))).scaled(spec.radius));
    }

    pub fn process(self: *State, world: *World, index: u32, spec: Config) !void {
        const w = world.data.weapons[index];
        // Orbit.SetActive (107f060) creates the blades together on
        // the Y axis. OrbitDamage first runs on the following turn.
        const activating = w.not_before != 0 and world.tick == w.not_before;
        if (activating) world.cycles[index].ready = @max(world.cycles[index].ready, world.tick +| 1);
        // Orbit.Process (107eb90) clamps acceleration only. Deceleration
        // can undershoot the resting speed for a single frame.
        const target: f32 = if (nearby(world, w.pos)) 15 else 3;
        self.speed = if (self.speed <= target) @min(target, self.speed + 0.5) else self.speed - 0.2;
        self.angle += self.speed;
        if (self.angle > 360) self.angle -= 360;
        var active = false;
        for (world.shots.items) |*shot| {
            if (shot.weapon != index or shot.orbit_index == model.none) continue;
            shot.pos = self.point(w.pos, spec, shot.orbit_index);
            shot.ttl = 1;
            active = true;
        }
        if (active) return;
        if (spec.count > model.max_entities) return error.TooManyProjectiles;
        for (0..spec.count) |i| {
            const k: u32 = @intCast(i);
            try world.queueShot(.{
                .id = world.next_shot,
                .weapon = index,
                .attack = w.attack,
                .orbit_index = k,
                .pos = if (activating) w.pos.add(.{ .y = spec.radius }) else self.point(w.pos, spec, k),
                .origin = w.pos,
                .dir = .{ .y = 1 },
                .pierce = spec.pierce,
                .height = w.height,
                .step = 0,
                .radius = 0,
                .ttl = 1,
            });
            world.next_shot += 1;
        }
    }
};
