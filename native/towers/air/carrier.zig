//! CreateTower.Exhausted publishes a fighter at the launcher endpoint.
//! Its ground footprint stays there while AirUnit moves independently.
const std = @import("std");
const World = @import("../../sim/world.zig").World;
const model = @import("../../catalog/model.zig");
const state = @import("../../sim/state/weapon.zig");
const air = @import("../../catalog/types/air.zig");
const Shot = @import("../../sim/state/projectile.zig").Shot;
pub const Plane = state.Plane;

pub fn find(w: *const World, key: i64) ?u32 {
    const start = w.data.firing;
    for (w.cycles[start..], w.data.weapons[start..], start..) |*cycle, *slot, i| {
        if (slot.controller and cycle.plane != null and cycle.plane.?.key == key) return @intCast(i);
    }
    return null;
}

// SubTowerFilter.FilterEmission (fb8950) includes unexhausted projectiles.
pub fn limited(w: *World, index: u32, count: u32) bool {
    const parent = w.data.weapons[index];
    var used: usize = 0;
    const factory = &w.shot_factory;
    var i: usize = 0;
    while (i < factory.carriers.items.len) {
        const r = factory.carriers.items[i];
        if (r.owner == parent.owner and r.slot == parent.slot) {
            const index_in_shots = if (r.projectile < factory.slots.items.len) factory.slots.items[r.projectile] else model.none;
            if (r.generation != parent.generation or index_in_shots >= w.shots.items.len or
                w.shots.items[index_in_shots].factory_slot != r.projectile)
            {
                _ = factory.carriers.swapRemove(i);
                continue;
            }
            used += 1;
        }
        i += 1;
    }
    for (w.cycles[w.data.firing..], w.data.weapons[w.data.firing..]) |*cycle, *slot| {
        if (slot.controller and cycle.plane != null and slot.owner == parent.owner and slot.slot == parent.slot) used += 1;
    }
    if (used >= count) return true;
    for ([_][]const Shot{ w.shots.items, w.created.items }) |shots| for (shots) |*shot| {
        if (shot.weapon == index and shot.ttl != 0 and w.attack(shot.attack).has(.carrier)) used += 1;
    };
    return used >= count;
}

fn extend(comptime T: type, a: std.mem.Allocator, old: []const T, n: usize) ![]T {
    const result = try a.alloc(T, old.len + n);
    @memcpy(result[0..old.len], old);
    return result;
}

pub fn create(w: *World, shot: *const Shot) !void {
    const parent = w.data.weapons[shot.weapon];
    if (parent.sold or shot.weapon >= w.data.firing) return;
    // Support may have become active since the launch. Bind the new
    // child against the current model, leaving the projectile unchanged.
    const cfg = w.attack(parent.attack).getPtr(.carrier) orelse return;
    if (shot.factory_slot != model.none) try w.shot_factory.carriers.append(w.alloc, .{
        .owner = parent.owner,
        .slot = parent.slot,
        .generation = parent.generation,
        .projectile = shot.factory_slot,
    });
    const first = w.cycles.len;
    const wing = w.aircraft.len;
    if (first + cfg.weapons.len > model.max_entities) return error.TooManyWeapons;
    const plane = try w.alloc.create(Plane);
    plane.* = .{
        .key = Plane.base + @as(i64, shot.id),
        .parent = parent.owner,
        .name = cfg.name,
        .pos = shot.pos,
        .range = cfg.range,
        .born = w.tick,
        .reset = cfg.reset,
    };
    var setup = try cfg.config().setup(cfg.mode, shot.pos, cfg.range, &.{}, 0);
    setup.initial.height = shot.height + cfg.height;
    // Tower.Initialise (d0d6c0) clears damage but retains pops.
    // FighterMovement.Initialise (1051d70) clears the path but not its
    // timer. Process (10521e0) steers toward zero until the next search.
    if (w.process_list.retired_fighters) |pool| if (pool.owner == parent.owner) {
        plane.pops = try pool.towers.take(w.alloc, w.tick) orelse 0;
        if (try pool.pilots.take(w.alloc, w.tick)) |timer| {
            setup.initial.pilot.?.timer = @intCast(timer);
            setup.initial.destination = .{};
        }
    };
    const designs = try extend(air.Setup, w.alloc, w.data.aircraft, 1);
    const aircraft = try extend(air.State, w.alloc, w.aircraft, 1);
    designs[wing] = setup;
    aircraft[wing] = setup.initial;
    // Only the ProcessList drives these slots. Leave the bound prefix and
    // every existing shot index unchanged, including retired owners.
    const weapons = try extend(model.Weapon, w.alloc, w.data.weapons, cfg.weapons.len);
    const cycles = try extend(state.Cycle, w.alloc, w.cycles, cfg.weapons.len);
    for (cfg.weapons, first..) |part, i| {
        weapons[i] = .{
            .owner = parent.owner,
            .slot = parent.slot,
            .generation = parent.generation,
            .controller = i == first,
            .air = @intCast(wing),
            .pos = parent.pos,
            .height = setup.initial.height,
            .mode = part.priority orelse if (cfg.sync_priority) parent.mode else cfg.mode,
            .income = parent.income,
            .attack = part.attack,
            .gate = part.gate,
            .ready = w.tick +| part.starting,
        };
        cycles[i] = .{ .plane = plane, .child = .ready, .ready = weapons[i].ready, .volley = 0 };
        try w.process_list.register(.{ .child_weapon = @intCast(i) });
    }
    // FighterMovement.Process runs after all attacks attached to this
    // AirUnit, before entities registered by later launches.
    try w.process_list.register(.{ .fighter_movement = @intCast(first) });
    w.data.aircraft = designs;
    w.aircraft = aircraft;
    w.data.weapons = weapons;
    w.cycles = cycles;
}
