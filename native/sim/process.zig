//! Weapon slots are grouped by owner for binding. Simulation.Simulate
//! (bf99d0) instead visits registered objects in order, and FlushProcessList
//! (bf18c0) removes destroyed entries. A new secondary can follow an older
//! attack on a different tower even when its owner's slot comes first.
const std = @import("std");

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
