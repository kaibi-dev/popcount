//! A ward is a stationary sub-tower with two mutually exclusive slow zones.
//! Its timer uses active simulation time and survives a round boundary.
const model = @import("../../catalog/model.zig");
const World = @import("../../sim/world.zig").World;
const Vec = @import("../../core/track.zig").Vec;

pub const Spec = struct {
    duration: u32,
    limit: u32,
    retry: u32,
    radius: f32,
    normal: f32,
    moab: f32,

    pub fn limited(spec: Spec, world: *const World, owner: i64) bool {
        var count: usize = 0;
        for (world.wards.items) |ward| {
            if (ward.owner == owner) count += 1;
        }
        return count >= spec.limit;
    }

    // CreateTower.Exhausted (fd4f30), with positionAtTarget set.
    pub fn place(spec: Spec, world: *World, owner: i64, pos: Vec) !void {
        if (world.wards.items.len == model.max_entities) return error.TooManyWards;
        try world.wards.append(world.alloc, .{
            .owner = owner,
            .pos = pos,
            .end = world.clock +| spec.duration,
            .spec = spec,
        });
    }
};

pub const Ward = struct { owner: i64, pos: Vec, end: u32, spec: Spec };

pub fn expire(world: *World) void {
    var n: usize = 0;
    for (world.wards.items) |ward| {
        if (ward.end <= world.clock) continue;
        world.wards.items[n] = ward;
        n += 1;
    }
    world.wards.items.len = n;
}

// Both zone rules use the same mutation id, including across upgrades.
pub fn scale(world: *const World, pos: Vec, layer: model.Layer) f32 {
    if (layer.slow_immune) return 1;
    for (world.wards.items) |ward| {
        const q = ward.spec;
        if (ward.pos.sub(pos).len2() <= q.radius * q.radius) return if (layer.moab) q.moab else q.normal;
    }
    return 1;
}
