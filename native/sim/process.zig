//! Weapon slots are grouped by owner for binding. Simulation.Simulate
//! (bf99d0) instead visits registered objects in order, and FlushProcessList
//! (bf18c0) removes destroyed entries. A new secondary can follow an older
//! attack on a different tower even when its owner's slot comes first.
const std = @import("std");

const Allocator = std.mem.Allocator;
const none = std.math.maxInt(u32);

pub const Entry = union(enum) {
    bloon: u32,
    shot: u32,
    sentry: u32,
    child_weapon: u32,
    fighter_movement: u32,
    suction: u32,
    timed_effect: struct { bloon: u32, order: u64 },
};

pub const ProcessList = struct {
    alloc: Allocator,
    active: std.ArrayList(Entry) = .empty,
    pending: std.ArrayList(Entry) = .empty,
    locked: bool = false,
    effect_order: u64 = 0,
    // Dense indices are derived from each world's own storage. Bloons
    // only move at compaction. Storm pulses and queued emissions can
    // move shots independently, so refresh those just before dispatch.
    bloons: Index = .empty,
    shots: Index = .empty,

    const Index = std.AutoHashMapUnmanaged(u32, u32);

    pub fn clone(list: *const ProcessList, a: Allocator) !ProcessList {
        return .{
            .alloc = a,
            .active = try list.active.clone(a),
            .pending = try list.pending.clone(a),
            .locked = list.locked,
            .effect_order = list.effect_order,
        };
    }

    pub fn lock(list: *ProcessList) void {
        std.debug.assert(!list.locked);
        list.locked = true;
    }

    pub fn register(list: *ProcessList, entry: Entry) !void {
        const entries = if (list.locked) &list.pending else &list.active;
        try entries.append(list.alloc, entry);
    }

    pub fn unlock(list: *ProcessList) !void {
        std.debug.assert(list.locked);
        try list.active.appendSlice(list.alloc, list.pending.items);
        list.pending.clearRetainingCapacity();
        list.locked = false;
    }

    pub fn registerEffect(list: *ProcessList, id: u32) !u64 {
        if (list.effect_order == std.math.maxInt(u64)) return error.TooManyEffects;
        list.effect_order += 1;
        try list.register(.{ .timed_effect = .{ .bloon = id, .order = list.effect_order } });
        return list.effect_order;
    }

    pub fn rebind(list: *ProcessList, slots: []const u32, live: u32) void {
        for ([_][]Entry{ list.active.items, list.pending.items }) |entries| {
            for (entries) |*entry| {
                const index = switch (entry.*) {
                    .child_weapon, .fighter_movement => |*slot| slot,
                    else => continue,
                };
                const slot = if (index.* < slots.len) slots[index.*] else none;
                // A sold owner's credit-only slot has no weapon turn.
                index.* = if (slot < live) slot else none;
            }
        }
    }

    fn indexItems(a: Allocator, index: *Index, items: anytype) !void {
        index.clearRetainingCapacity();
        try index.ensureTotalCapacity(a, @intCast(items.len));
        for (items, 0..) |*item, i| index.putAssumeCapacity(item.id, @intCast(i));
    }

    pub fn registerBloon(list: *ProcessList, id: u32, index: usize) !void {
        try list.bloons.put(list.alloc, id, @intCast(index));
        try list.register(.{ .bloon = id });
    }

    pub fn indexBloons(list: *ProcessList, items: anytype) !void {
        try indexItems(list.alloc, &list.bloons, items);
    }

    pub fn indexShots(list: *ProcessList, items: anytype) !void {
        try indexItems(list.alloc, &list.shots, items);
    }

    // Sentry storage is always a stable subsequence. Before PCAT 107
    // multiple units can share the default id, so consume each only once.
    pub fn sentryIndex(items: anytype, next: *usize, id: u32) ?usize {
        const i = next.*;
        if (i == items.len or items[i].id != id) return null;
        next.* += 1;
        return i;
    }

    pub fn flush(list: *ProcessList, world: anytype) !void {
        std.debug.assert(!list.locked);
        try list.indexShots(world.shots.items);
        for (world.created.items) |*shot| try list.shots.put(list.alloc, shot.id, none);
        var kept: usize = 0;
        var sentry: usize = 0;
        for (list.active.items) |entry| {
            switch (entry) {
                .bloon => |id| if (!list.bloons.contains(id)) continue,
                .shot => |id| if (!list.shots.contains(id)) continue,
                .suction => |id| {
                    const i = list.bloons.get(id) orelse continue;
                    if (world.bloons.items[i].held_by == none) continue;
                },
                .sentry => |id| _ = sentryIndex(world.sentries.items, &sentry, id) orelse continue,
                .child_weapon, .fighter_movement => |slot| if (slot == none) continue,
                .timed_effect => |timer| {
                    const i = list.bloons.get(timer.bloon) orelse continue;
                    for (world.bloons.items[i].effects) |e| {
                        if (e.registration.order == timer.order) break;
                    } else continue;
                },
            }
            list.active.items[kept] = entry;
            kept += 1;
        }
        list.active.items.len = kept;
    }

    // Only imports lack a live list. Saved sentries and delegates delimit
    // runs of older bloons and shots. Within an undelimited run the legacy
    // simulation moved imported bloons before imported projectiles.
    const Boundary = struct {
        bloon: u32,
        shot: u32,
        entry: Entry,

        fn less(_: void, a: Boundary, b: Boundary) bool {
            if (a.shot != b.shot) return a.shot < b.shot;
            if (a.bloon != b.bloon) return a.bloon < b.bloon;
            if (a.entry == .sentry) return b.entry != .sentry;
            return b.entry != .sentry and a.entry.timed_effect.order < b.entry.timed_effect.order;
        }
    };

    pub fn load(list: *ProcessList, world: anytype) !void {
        var bounds: std.ArrayList(Boundary) = .empty;
        defer bounds.deinit(list.alloc);
        for (world.sentries.items) |unit| try bounds.append(list.alloc, .{
            .bloon = unit.next_bloon,
            .shot = unit.next_shot,
            .entry = .{ .sentry = unit.id },
        });
        for (world.bloons.items) |*b| {
            for (b.effects) |e| {
                const r = e.registration;
                if (r.order == 0) continue;
                list.effect_order = @max(list.effect_order, r.order);
                try bounds.append(list.alloc, .{
                    .bloon = if (r.bloon == 0) none else @max(r.bloon, b.id +| 1),
                    .shot = if (r.shot == 0) none else r.shot,
                    .entry = .{ .timed_effect = .{ .bloon = b.id, .order = r.order } },
                });
            }
        }
        std.mem.sort(Boundary, bounds.items, {}, Boundary.less);
        var bi: usize = 0;
        var si: usize = 0;
        const bloons = world.bloons.items;
        const shots = world.data.shots;
        for (bounds.items) |bound| {
            while (bi < bloons.len and bloons[bi].id < bound.bloon) : (bi += 1)
                try list.register(.{ .bloon = bloons[bi].id });
            while (si < shots.len and shots[si].id < bound.shot) : (si += 1)
                try list.register(.{ .shot = shots[si].id });
            try list.register(bound.entry);
        }
        for (bloons[bi..]) |*b| try list.register(.{ .bloon = b.id });
        for (shots[si..]) |*shot| try list.register(.{ .shot = shot.id });
        for (bloons) |*b| if (b.held_by != none) {
            try list.register(.{ .suction = b.id });
        };
        // PCAT 96 has deadlines but no delegate identity. Give each live
        // timer a private identity without mutating the shared catalog.
        for (bloons) |*b| {
            var copy: ?[]@import("../catalog/types/status.zig").Active = null;
            for (b.effects, 0..) |e, i| {
                if (e.due == null or e.registration.order != 0) continue;
                const spec = world.data.effects[e.spec];
                if (spec.event != .ProjectileOverTimeModel and (spec.dot == none or spec.hex != 0)) continue;
                if (copy == null) copy = try list.alloc.dupe(@TypeOf(e), b.effects);
                copy.?[i].registration.order = try list.registerEffect(b.id);
            }
            if (copy) |effects| b.effects = effects;
        }
    }
};

// Model updates reuse existing behaviors before appending new ones.
// Preserve their registration order even when setup has no live World yet.
// A weapon name is local to its attack. Use occurrence order for
// identical pairs and for older catalogs without attack names.
pub fn upgraded(a: std.mem.Allocator, before: anytype, after: @TypeOf(before), attacks: anytype, previous: []const u32) ![]const u32 {
    if (after.len < 2 or before.len == 0) return &.{};
    const result = try a.alloc(u32, after.len);
    for (result, 0..) |*slot, i| slot.* = @intCast(i);
    var n: usize = 0;
    for (0..before.len) |k| {
        const old = before[if (previous.len == before.len) previous[k] else k];
        const prior = &attacks[old.attack];
        const name = prior.weapon_name;
        if (name.len == 0) continue;
        for (result[n..], n..) |slot, i| {
            const next = &attacks[after[slot].attack];
            if (!std.mem.eql(u8, name, next.weapon_name) or !std.mem.eql(u8, prior.attack_name, next.attack_name)) continue;
            std.mem.copyBackwards(u32, result[n + 1 .. i + 1], result[n..i]);
            result[n] = slot;
            n += 1;
            break;
        }
    }
    for (result, 0..) |slot, i| if (slot != i) return result;
    a.free(result);
    return &.{};
}

pub const Order = struct {
    slots: []u32,

    pub fn init(a: std.mem.Allocator, first: u32, end: u32) !Order {
        const slots = try a.alloc(u32, end - first);
        for (slots, first..) |*slot, i| slot.* = @intCast(i);
        return .{ .slots = slots };
    }

    // Keep surviving registrations in the same relative order. Move only
    // indices, preserving all references from shots, abilities and towers.
    pub fn restore(order: Order, prior: Order, previous: anytype, current: @TypeOf(previous)) void {
        var n: usize = 0;
        for (prior.slots) |old| {
            const before = &previous[old];
            for (order.slots[n..], n..) |slot, i| {
                const after = &current[slot];
                if (before.owner != after.owner or before.slot != after.slot) continue;
                if (i != n) {
                    std.mem.copyBackwards(u32, order.slots[n + 1 .. i + 1], order.slots[n..i]);
                    order.slots[n] = slot;
                }
                n += 1;
                break;
            }
        }
    }
};
