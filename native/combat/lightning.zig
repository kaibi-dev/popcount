//! Lightning.Process and the short-range query used by a storm's interval emitter.
const projectile = @import("projectile.zig");
const model = @import("../catalog/model.zig");
const World = @import("../sim/world.zig").World;
const Shot = projectile.Shot;
const Bloon = @import("../bloons/bloon.zig").Bloon;
const Vec = @import("../core/track.zig").Vec;
const Bracket = @import("seeking.zig").Bracket;
const damage = @import("damage.zig");

pub const Rule = @import("../catalog/types/projectiles.zig").Lightning.Rule;
pub const Snapshot = @import("../catalog/types/projectiles.zig").Lightning.Snapshot;
pub const Chain = @import("../sim/state/lightning.zig").Chain;
pub const Bolt = @import("../sim/state/lightning.zig").Bolt;

pub fn hitOffset(shot: *const Shot, b: *const Bloon, world: *const World, reach: f32, proxy: Bracket) ?Vec {
    // BloonManager.GetTargets (130b070) supplies the segment test
    // separately from the extended reach of a blimp collision circle.
    const center = if (world.cached and !b.offTrack()) world.data.paths[proxy.path].center(world.caches[proxy.path], proxy.distance) else b.pos;
    const limit = reach + @as(f32, if (world.cached and !b.offTrack()) 2 else 0);
    const distance2 = center.sub(shot.pos).len2();
    if (world.cached and !@import("seeking.zig").inBlimpQuery(distance2, reach)) return null;
    if (distance2 <= limit * limit) return .{};
    for (world.data.layers[b.layer].circles) |circle| {
        const offset = b.offset(world.collisionAxis(b.layer).*, circle);
        const point = b.pos.add(offset);
        const r = reach + circle[2];
        if (point.sub(shot.pos).len2() < r * r) return offset;
    }
    return null;
}

fn before(world: *const World, a: Bracket, b: Bracket, last: bool) bool {
    // CompareBracketLast (10d5d40) compares segment distanceUntilLeak.
    // Targetting.GetTargets (131ac50) then visits the segment's proxies
    // in insertion order, including ties within a segment.
    if (last) {
        const left = world.data.paths[a.path];
        const right = world.data.paths[b.path];
        return left.remaining(left.midpoint(a.distance)) > right.remaining(right.midpoint(b.distance));
    }
    if (a.path != b.path) return a.path < b.path;
    return @trunc(a.distance / 7) < @trunc(b.distance / 7);
}

// Random uses the traversal order from PathManager.GetPathSegmentsInRange.
// BloonManager.GetTargets sorts brackets only for First, Last and Close.
// The path's own list preserves insertion order inside each bracket.
pub fn find(world: *const World, shot: *const Shot, reach: f32, last: bool, dest: []u32) usize {
    return select(world, shot, reach, last, dest, null);
}

fn select(world: *const World, shot: *const Shot, reach: f32, last: bool, dest: []u32, offsets: ?[]Vec) usize {
    if (dest.len == 0) return 0;
    const a = world.attack(shot.attack);
    var best: [32]Bracket = undefined;
    var count: usize = 0;
    // Path.Process fixed bracket membership before movement. Collision
    // circles still use the live position when Lightning.Process runs.
    const saved = world.brackets.items;
    const use_saved = shot.bolt != null and saved.len != 0;
    var order = if (use_saved) world.factory.order(saved.len) else world.factoryOrder();
    // Targetting.GetTargets (131ac50) first tries GetGlobalBest
    // (131a3e0). Only if the global Last fails the range or hit filter
    // does the single-target search fall back to bracket order.
    if (last and dest.len == 1 and use_saved) {
        const i = world.targets.preferred(.{ .last = true, .exclude_camo = false, .exclude_moab = false });
        if (i < saved.len) {
            const b = &world.bloons.items[i];
            if (!b.offTrack() and projectile.allows(shot, world, b, a) and !shot.bolt.?.chain.contains(b)) {
                if (hitOffset(shot, b, world, reach, saved[i])) |offset| {
                    dest[0] = b.id;
                    if (offsets) |out| out[0] = offset;
                    return 1;
                }
            }
        }
    }
    // Targetting.GetTargets (131ac50) tries the path before the
    // off-track grid. MoveWithWind can change tracks during collision.
    const grid = use_saved and world.cached;
    while (order.next()) |i| {
        const b = &world.bloons.items[i];
        const proxy: Bracket = if (use_saved) saved[i] else .{ .path = b.path, .distance = b.distance };
        if (grid and b.offTrack()) continue;
        if (count == dest.len and !before(world, proxy, best[count - 1], last)) continue;
        if (!projectile.allows(shot, world, b, a)) continue;
        if (shot.bolt) |bolt| if (bolt.chain.contains(b)) continue;
        const offset = hitOffset(shot, b, world, reach, proxy) orelse continue;
        count = @min(count + 1, dest.len);
        var j = count - 1;
        while (j > 0 and before(world, proxy, best[j - 1], last)) : (j -= 1) {
            best[j] = best[j - 1];
            dest[j] = dest[j - 1];
            if (offsets) |out| out[j] = out[j - 1];
        }
        best[j] = proxy;
        dest[j] = b.id;
        if (offsets) |out| out[j] = offset;
    }
    if (grid and count < dest.len) {
        var q = world.collisions.query(shot.pos, reach, false, false);
        while (q.candidate()) |i| {
            if (i >= world.bloons.items.len) continue;
            const b = &world.bloons.items[i];
            if (!b.offTrack() or !projectile.allows(shot, world, b, a) or shot.bolt.?.chain.contains(b)) continue;
            const layer = world.data.layers[b.layer];
            if (!q.matches(b.pos, layer.radius, layer.circles, b.axis)) continue;
            dest[count] = b.id;
            if (offsets) |out| out[count] = .{};
            count += 1;
            if (count == dest.len) break;
        }
    }
    return count;
}

pub fn advance(world: *World, shot: *Shot, rule: Rule) !void {
    if (shot.bolt == null) shot.bolt = try Bolt.create(world.alloc, shot.id);
    const bolt = &shot.bolt.?;
    if (bolt.wait == 0) {
        const idx = world.indexOf(shot.target) orelse {
            shot.ttl = 0;
            return;
        };
        const b = &world.bloons.items[idx];
        shot.pos = b.pos.add(shot.motion.offset);
        // Lightning.Process (ff06d0) restores the projectile's previous
        // Z on the target position before setting the boxed position.
        if (projectile.allows(shot, world, b, world.attack(shot.attack))) try damage.strike(world, shot, idx);
        bolt.wait = @max(rule.delay, 1);
        return;
    }
    bolt.wait -= 1;
    if (bolt.wait > 0) return;
    var ids: [32]u32 = undefined;
    var offsets: [32]Vec = undefined;
    const count = select(world, shot, rule.reach, rule.last, ids[0..rule.splits], &offsets);
    if (count == 0) {
        shot.ttl = 0;
        return;
    }
    for (ids[0..count]) |id| try bolt.chain.reserve(world.alloc, id, world.next_bloon);
    shot.target = ids[0];
    shot.motion.offset = .{};
    for (ids[1..count], offsets[1..count]) |id, shift| {
        if (world.created.items.len >= model.max_entities) return error.TooManyProjectiles;
        // Lightning.Process (ff06d0) sets only the bloon on the main
        // bolt. CreateSplit (fefee0) copies the entire secondary Target,
        // including the circle offset sampled during target selection.
        // CreateSplit (fefee0) emits through BaseEmit (f2dd80), which
        // raises the eject point to the live target's surface.
        const target = &world.bloons.items[world.indexOf(id).?];
        const surface = @import("../bloons/geometry.zig").height(target, world) - world.data.layers[target.layer].heightOffset();
        const child = Shot{
            .motion = .{ .offset = shift },
            .id = world.next_shot,
            .weapon = shot.weapon,
            .attack = shot.attack,
            .target = id,
            .pos = shot.pos,
            .origin = shot.pos,
            .dir = .{ .y = 1 },
            .height = @max(shot.height, surface),
            .pierce = shot.pierce,
            .step = shot.step,
            .radius = shot.radius,
            .ttl = world.attack(shot.attack).lifetime,
            .bolt = .{ .chain = bolt.chain },
            .inherit_camo = shot.inherit_camo,
        };
        world.next_shot += 1;
        try world.queueShot(child);
    }
}
