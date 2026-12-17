//! LineProjectileEmission samples the collision grid along the beam.
const std = @import("std");
const Vec = @import("../core/track.zig").Vec;
const model = @import("../catalog/model.zig");
const World = @import("../sim/world.zig").World;
const projectile = @import("projectile.zig");
const Shot = projectile.Shot;
const damage = @import("damage.zig");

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

    pub fn emit(self: *State, world: *World, line: Line, shot: *Shot, origin: Vec, target: Vec) !void {
        const a = world.attack(shot.attack);
        var length: f32 = 400;
        if (line.from_target > 0) {
            shot.pos = target;
            length = line.from_target;
        } else if (line.to_target) {
            length = @sqrt(origin.sub(target).len2());
            if (line.speed > 0) {
                self.target_magnitude = length;
                length = @max(0, self.magnitude);
            }
        }
        const norm = @sqrt(shot.dir.len2());
        if (norm > 0) shot.dir = .{ .x = shot.dir.x / norm, .y = shot.dir.y / norm };
        var end = shot.pos.add(shot.dir.scaled(length));
        if (!line.through) {
            if (world.data.terrain.intersect(shot.pos, end, shot.height)) |hit| {
                length *= hit.time;
                end = shot.pos.add(shot.dir.scaled(length));
            }
        }
        world.contacts.clearRetainingCapacity();
        // GetInLine.MoveNext (2ec3050) starts one radius from the
        // eject point and queries the grid once per diameter. The weapon
        // orders the results by squared distance to the origin (f3f1d0).
        var distance = shot.radius;
        while (distance > 0 and distance <= length) {
            const sample = shot.pos.add(shot.dir.scaled(distance));
            var candidates = world.collisions.query(sample, shot.radius, false, false);
            while (candidates.candidate()) |index| {
                if (index >= world.bloons.items.len) continue;
                const b = &world.bloons.items[index];
                const layer = world.data.layers[b.layer];
                if (!candidates.matches(b.pos, layer.radius, layer.circles, world.collisionAxis(b.layer).*)) continue;
                if (!shot.allows(world, b, a)) continue;
                try world.contacts.append(world.alloc, .{ .distance = b.pos.sub(shot.pos).len2(), .index = index });
            }
            const next = distance + shot.radius * 2;
            if (next <= distance) break;
            distance = next;
        }
        const hits = world.contacts.items;
        std.mem.sort(projectile.Contact, hits, {}, projectile.Contact.less);
        if (line.first != model.none and hits.len != 0) {
            const first = hits[0].index;
            var child = impact(world, shot, line.first, world.bloons.items[first].pos);
            try damage.strike(world, &child, first);
        }
        for (hits) |hit| {
            if (shot.pierce == 0) break;
            const b = &world.bloons.items[hit.index];
            if (b.hp > 0 and !shot.hasHit(b.id)) try damage.strike(world, shot, hit.index);
        }
        if (line.end != model.none and (shot.pierce != 0 or !line.shared)) {
            var child = impact(world, shot, line.end, end);
            if (line.shared) child.pierce = shot.pierce;
            try world.queueShot(child);
        }
    }
};

fn impact(world: *World, source: *const Shot, attack: u32, pos: Vec) Shot {
    const a = world.attack(attack);
    const id = world.next_shot;
    world.next_shot += 1;
    return .{ .id = id, .weapon = source.weapon, .attack = attack, .pos = pos, .dir = source.dir, .origin = pos, .step = a.step, .height = 0, .ttl = a.duration(&world.rng), .pierce = a.pierce, .radius = a.radius };
}
