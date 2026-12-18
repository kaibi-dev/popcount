//! Magus Perfectus uses its own graveyard, separate from ordinary necromancers.
//! One state controls both the tower and its orbiting phoenix.
const specs = @import("../catalog/types/weapons.zig");
const model = @import("../catalog/model.zig");
const World = @import("../sim/world.zig").World;
const Shot = @import("../combat/projectile.zig").Shot;
pub const Config = specs.Magus.Config;
pub const Mode = @import("../sim/state/magus.zig").Mode;
pub const Gate = specs.Magus.Gate;
pub const Zombie = specs.Magus.Zombie;
pub const Rebirth = specs.Magus.Rebirth;
pub const Split = specs.Magus.Split;
pub const State = @import("../sim/state/magus.zig").State;

pub fn rebirth(s: *State, w: *World, slot: u32, q: Rebirth, reach: f32) !void {
    const src = w.data.weapons[slot];
    var spent = s.mana;
    s.mana = 0;
    s.phoenix_until = w.clock +| q.duration;
    try @import("frost.zig").emit(w, slot, q.explosion, src.pos, src.height);
    try @import("supply.zig").segments(w, &w.scatter, src.pos, reach, null);
    const spots = w.scatter.items;
    if (spots.len != 0) for (0..q.limit) |_| {
        // SpawnZombieZOMGs (1180fa0) uses a strict comparison.
        if (spent <= q.cost) break;
        spent -= q.cost;
        const spot = spots[w.rng.between(0, @intCast(spots.len))];
        try emit(w, slot, q.zombie, spot.path, spot.center, &.{});
    };
    try w.flush();
}

pub fn emit(w: *World, slot: u32, attack: u32, lane: u32, distance: f32, hits: []const u32) !void {
    const a = w.attack(attack);
    const path = w.data.paths[lane];
    const cache = w.caches[lane];
    const d = @max(0, @min(distance, path.length));
    const pos = path.point(cache, d);
    var shot = Shot{
        .id = w.next_shot,
        .weapon = slot,
        .attack = attack,
        .pos = pos,
        .origin = pos,
        .dir = .{ .y = 1 },
        .ttl = a.lifetime,
        .pierce = a.pierce,
        .step = a.step,
        .radius = a.radius,
        .height = cache.height(d) + 20,
        .motion = .{ .rail = .{ .path = lane, .distance = d, .offset = .{}, .dz = 0, .reverse = true } },
    };
    if (hits.len != 0) try shot.hits.appendSlice(w.alloc, hits);
    // Splits and kills run while World.projectiles holds a pointer
    // into shots. Growing that list here would invalidate the source
    // whenever a branch happened to have a different spare capacity.
    if (w.created.items.len >= model.max_entities) return error.TooManyProjectiles;
    try w.queueShot(shot);
    w.next_shot += 1;
}

pub fn split(w: *World, parent: *const Shot, t: model.Trigger, q: Split) !void {
    const rail = parent.motion.rail orelse return;
    const origin = rail.distance - @as(f32, @floatFromInt(q.count - 1)) * q.spacing * 0.5;
    for (0..q.count) |i| {
        try emit(w, parent.weapon, t.child, rail.path, origin + q.spacing * @as(f32, @floatFromInt(i)), if (t.pass_hits) parent.hits.items else &.{});
    }
}
