//! Live bloon geometry uses the current path cache and layer.
const Bloon = @import("../catalog/types/bloon.zig").Bloon;
const Vec = @import("../core/track.zig").Vec;

// DistanceToPointInfoBloon (12ad690) offsets the entity above
// the path. Track segment targets keep the raw path height instead.
pub fn trackHeight(b: *const Bloon, world: anytype) f32 {
    const cache = world.caches[b.path];
    if (cache.count == 0) return cache.height(b.distance);
    const layer = &world.data.layers[b.layer];
    return cache.height(b.distance) + layer.heightOffset();
}

pub fn height(b: *const Bloon, world: anytype) f32 {
    return b.altitude orelse trackHeight(b, world);
}

pub fn center(b: *const Bloon, world: anytype) Vec {
    return if (world.cached and !b.offTrack()) world.data.paths[b.path].center(world.caches[b.path], b.distance) else b.pos;
}
