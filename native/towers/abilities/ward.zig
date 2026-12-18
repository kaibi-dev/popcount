//! A ward is a stationary sub-tower with two mutually exclusive slow zones.
//! Its timer uses active simulation time and survives a round boundary.
const std = @import("std");
const model = @import("../../catalog/model.zig");
const World = @import("../../sim/world.zig").World;
const Vec = @import("../../core/track.zig").Vec;
pub const Spec = @import("../../catalog/types/abilities.zig").Ward.Spec;

pub fn limited(spec: Spec, world: *const World, owner: i64) bool {
    var count: usize = 0;
    for (world.wards.items) |ward| {
        if (ward.owner == owner) count += 1;
    }
    return count >= spec.limit;
}

// CreateTower.Exhausted (fd4f30), with positionAtTarget set.
pub fn place(spec: Spec, world: *World, owner: i64, pos: Vec, shot: u32) !void {
    if (world.wards.items.len == model.max_entities) return error.TooManyWards;
    try world.wards.append(world.alloc, .{
        .next_bloon = world.next_bloon,
        .key = Ward.base + @as(i64, shot),
        .owner = owner,
        .pos = pos,
        .end = world.clock +| spec.duration,
        .spec = spec,
    });
}

pub const Ward = @import("../../sim/state/abilities.zig").Ward;

pub fn find(world: *const World, key: i64) ?*const Ward {
    for (world.wards.items) |*unit| if (unit.key == key) return unit;
    return null;
}

fn matches(ward: Ward, entry: model.Zone) bool {
    return entry.group == 0 and entry.until == ward.end and std.meta.eql(entry.pos, ward.pos);
}

// A rebind can remove the owner before TowerExpire.Process (10e38d0).
pub fn activeZone(world: *const World, entry: model.Zone) bool {
    if (entry.until <= world.clock) return false;
    for (world.wards.items) |ward| if (matches(ward, entry)) return true;
    return false;
}

pub fn expire(world: *World) void {
    var n: usize = 0;
    for (world.wards.items) |ward| {
        if (ward.end <= world.clock) continue;
        world.wards.items[n] = ward;
        n += 1;
    }
    world.wards.items.len = n;
}

// SlowBloonsZone.Attatched (10c0f60) registers a zone after the
// existing bloons. Zoned.Process (29ab3a0) first runs on the next
// tick. Older bloons have already moved when that callback runs.
pub fn update(world: *World, id: u32, pos: Vec, layer: model.Layer, after: bool) !void {
    const active = &world.process_list.slow_zones;
    for (world.wards.items) |ward| {
        if ((id < ward.next_bloon) != after) continue;
        const q = ward.spec;
        if (world.clock <= ward.end -| q.duration) continue;
        const inside = !layer.slow_immune and ward.pos.sub(pos).len2() <= q.radius * q.radius;
        const scale = if (layer.moab) q.moab else q.normal;
        if (!active.contains(id)) {
            if (!inside) continue;
            try active.put(world.alloc, id, .empty);
        }
        const entries = active.getPtr(id).?;

        for (entries.items, 0..) |*e, i| {
            if (!matches(ward, e.zone)) continue;
            if (!inside) {
                _ = entries.orderedRemove(i);
            } else if (scale != e.zone.scale) {
                e.zone.scale = scale;
                e.cleared = false;
            }
            break;
        } else {
            if (inside) try entries.append(world.alloc, .{ .zone = zone(ward, scale) });
        }
    }
}

// Compiled slow zones have a nonzero group bit. All ward zones share
// the remaining zero sentinel and their own non-stacking mutation ID.
fn zone(ward: Ward, scale: f32) model.Zone {
    return .{
        .until = ward.end,
        .pos = ward.pos,
        .radius = ward.spec.radius,
        .group = 0,
        .exclude = 0,
        .include = 0,
        .invisible = false,
        .scale = scale,
        .grow = false,
    };
}

test "ward zone processes older bloons after movement and new children before it" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var world: World = undefined;
    world.alloc = arena.allocator();
    world.process_list = .{ .alloc = world.alloc };
    world.wards = .empty;
    world.clock = 10;
    world.next_bloon = 2;
    const spec = Spec{ .radius = 32, .duration = 900, .moab = 0.7, .normal = 0.4, .limit = 2, .retry = 1 };
    try place(spec, &world, 1, .{}, 42);
    var layer = model.Layer{ .hp = 1, .step = 1, .speed = 1, .radius = 1, .danger = 1, .cash = 1, .leak = 1, .properties = 0, .camo = false, .moab = true, .distribute = true };
    const zones = &world.process_list.slow_zones;
    try update(&world, 1, .{}, layer, true);
    try std.testing.expect(!zones.contains(1));
    world.clock += 1;
    try update(&world, 1, .{}, layer, false);
    try update(&world, 2, .{}, layer, false);
    try std.testing.expect(!zones.contains(1));
    try std.testing.expectEqual(spec.moab, zones.get(2).?.items[0].zone.scale);
    try update(&world, 1, .{}, layer, true);
    zones.getPtr(1).?.items[0].cleared = true;
    try update(&world, 1, .{}, layer, true);
    try std.testing.expect(zones.get(1).?.items[0].cleared);
    layer.moab = false;
    try update(&world, 1, .{}, layer, true);
    try std.testing.expect(!zones.get(1).?.items[0].cleared);
    try std.testing.expectEqual(spec.normal, zones.get(1).?.items[0].zone.scale);
    try update(&world, 1, .{ .x = 33 }, layer, true);
    try std.testing.expectEqual(0, zones.get(1).?.items.len);
    const entry = zones.get(2).?.items[0].zone;
    try std.testing.expect(activeZone(&world, entry));
    world.wards.clearRetainingCapacity();
    try std.testing.expect(!activeZone(&world, entry));
}
