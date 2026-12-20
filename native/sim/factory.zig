//! The process list stays in creation order. The factory's public list
//! instead reuses holes from its tail when Simulation.Simulate flushes it.
const std = @import("std");
const none = std.math.maxInt(u32);

/// Translation from pre-movement process indices into the compact list.
/// Scratch storage is valid until the next compaction.
pub const Remap = struct {
    first: u32 = none,
    indices: []const u32 = &.{},

    pub fn translate(self: Remap, old: u32) u32 {
        if (old == none or old < self.first) return old;
        return self.indices[old - self.first];
    }
};

pub const Iterator = struct {
    slots: []const u32,
    tail: u32,
    end: u32,
    slot: u32 = none,

    pub fn next(it: *Iterator) ?u32 {
        while (it.slots.len != 0) {
            it.slot +%= 1;
            const index = it.slots[0];
            it.slots = it.slots[1..];
            if (index < it.end) return index;
        }
        if (it.tail >= it.end) return null;
        it.slot +%= 1;
        it.tail += 1;
        return it.tail - 1;
    }
};

pub const Factory = struct {
    // Slots point into a dense process list, with none for a destroyed entry.
    // New actors after the last compaction form an implicit ordered tail.
    slots: std.ArrayList(u32) = .empty,
    live: u32 = 0,
    epoch: u32 = 0,
    previous_live: u32 = 0,
    pool_size: u32 = 0,
    remap: std.ArrayList(u32) = .empty,
    carriers: std.ArrayList(Carrier) = .empty,
    instant_pending: bool = false,
    growth: Growth = .{},

    // Distance-trigger behaviors have their own factory, independent of
    // projectile slots. CheckFraction (fc38a0) caches the first tower.
    pub const Growth = struct {
        const Vec = @import("../core/track.zig").Vec;
        const Entry = struct { shot: u32, origin: ?Vec = null };
        entries: std.ArrayList(Entry) = .empty,
        active: usize = 0,
        previous: usize = 0,

        pub fn create(g: *Growth, a: std.mem.Allocator, id: u32) !void {
            if (g.active == g.entries.items.len) try g.entries.append(a, .{ .shot = id });
            g.entries.items[g.active].shot = id;
            g.active += 1;
        }

        pub fn origin(g: *Growth, id: u32, pos: Vec) Vec {
            for (g.entries.items[0..g.active]) |*entry| {
                if (entry.shot != id) continue;
                if (entry.origin == null) entry.origin = pos;
                entry.shot = none;
                return entry.origin.?;
            }
            return pos;
        }

        // Factory.Flush (1eaaa50) swaps holes with the last live entry
        // before Factory.Create (1eaa170) can reuse the inactive suffix.
        fn compact(g: *Growth) void {
            const created = g.active -| g.previous;
            var i: usize = 0;
            while (i < g.active) {
                if (g.entries.items[i].shot == none) {
                    g.active -= 1;
                    std.mem.swap(Entry, &g.entries.items[i], &g.entries.items[g.active]);
                } else i += 1;
            }
            const free = g.entries.items.len - g.active;
            const retained: usize = @intFromFloat(@as(f32, @floatFromInt(free)) * 0.9);
            g.entries.items.len = g.active + @max(retained, @min(created, free));
            g.previous = g.active;
        }
    };

    const Carrier = struct { owner: i64, slot: u32, generation: u32, projectile: u32 };

    pub fn order(f: *const Factory, count: usize) Iterator {
        return .{ .slots = f.slots.items, .tail = f.live, .end = @intCast(count) };
    }

    pub fn actor(f: *const Factory, slot: u32, count: usize) ?usize {
        const index = if (slot < f.slots.items.len) f.slots.items[slot] else f.live + (slot - f.slots.items.len);
        return if (index < count) index else null;
    }

    pub fn clone(f: *const Factory, a: std.mem.Allocator) !Factory {
        var copy = f.*;
        // Remapping scratch belongs to the source simulation arena.
        copy.remap = .empty;
        copy.slots = try f.slots.clone(a);
        copy.carriers = try f.carriers.clone(a);
        copy.growth.entries = try f.growth.entries.clone(a);
        return copy;
    }

    // An instant emission can be created and destroyed between visits.
    // Commit the preceding, still implicit tail first. The new slot stays
    // vacant until Flush unless the projectile survives (e.g. a bounce).
    pub fn instant(f: *Factory, a: std.mem.Allocator, items: anytype) !u32 {
        f.instant_pending = true;
        var first = items.len;
        while (first > 0 and items[first - 1].factory_slot == none) first -= 1;
        try f.slots.ensureUnusedCapacity(a, items.len - first + 1);
        for (items[first..], first..) |*shot, i| {
            shot.factory_slot = @intCast(f.slots.items.len);
            f.slots.appendAssumeCapacity(@intCast(i));
        }
        const slot: u32 = @intCast(f.slots.items.len);
        f.slots.appendAssumeCapacity(none);
        return slot;
    }

    // Traps, storm pulses and round transitions can remove shots outside
    // the regular pass. Rebuild their dense indices from surviving slots.
    pub fn shots(f: *Factory, a: std.mem.Allocator, items: anytype, tick: u32, round_end: bool) !void {
        // Shot removal is stable and ordinary emissions append unassigned
        // slots. If the last old shot still occupies its dense position,
        // the entire prefix survived. Instant emissions can preassign slots.
        var first: usize = 0;
        if (!f.instant_pending and f.live != 0 and f.live <= items.len) {
            const slot = items[f.live - 1].factory_slot;
            if (slot != none and f.slots.items[slot] == f.live - 1) first = f.live;
        }
        if (first == 0 and (f.live != 0 or f.instant_pending)) @memset(f.slots.items, none);
        for (items[first..], first..) |*shot, i| {
            if (shot.factory_slot == none) {
                shot.factory_slot = @intCast(f.slots.items.len);
                try f.slots.append(a, @intCast(i));
            } else f.slots.items[shot.factory_slot] = @intCast(i);
        }
        f.live = @intCast(items.len);
        f.instant_pending = false;
        if (round_end or f.epoch != tick / 60) {
            f.growth.compact();
            // SubTowerFilter (fb8950) retains the actual projectile object.
            // A later emission can reuse it before the next filter check.
            const reuse = try f.flush(a, items.len, true);
            for (f.carriers.items) |*r| {
                const id = r.projectile;
                if (id >= reuse.len) {
                    if (id >= f.pool_size) r.projectile = none;
                    continue;
                }
                r.projectile = reuse[id];
                if (r.projectile == none) for (f.slots.items, 0..) |i, slot| {
                    if (items[i].factory_slot == id) {
                        r.projectile = @intCast(slot);
                        break;
                    }
                };
            }
            f.epoch = tick / 60;
            for (f.slots.items, 0..) |i, slot| items[i].factory_slot = @intCast(slot);
        }
    }

    // Simulation.Simulate (bf99d0) flushes before processing every 60th
    // frame. Factory<T>.Flush (1eaaa50) rechecks each vacated slot after
    // swapping in the last actor. Idle ticks can cross several boundaries.
    pub fn begin(f: *Factory, a: std.mem.Allocator, tick: u32, count: usize) ![]const u32 {
        const epoch = tick / 60;
        if (epoch == f.epoch) return &.{};
        const reuse = try f.flush(a, count, true);
        f.epoch = epoch;
        return reuse;
    }

    // Factory.Create (1eaa170) takes the first inactive object. Flush
    // swaps each destroyed object into the inactive suffix, then trims
    // that pool. The last filled collision grid still holds references.
    pub fn flush(f: *Factory, a: std.mem.Allocator, count: usize, comptime track_pool: bool) ![]const u32 {
        const total: u32 = @intCast(f.slots.items.len + count - f.live);
        if (track_pool) {
            const created = total -| f.previous_live;
            const free = @max(f.pool_size, total) - count;
            const retained: u32 = @intFromFloat(@as(f32, @floatFromInt(free)) * 0.9);
            f.previous_live = @intCast(count);
            f.pool_size = f.previous_live + @max(retained, @min(created, @as(u32, @intCast(free))));
        }
        if (f.slots.items.len == f.live) return &.{};
        try f.slots.ensureUnusedCapacity(a, count - f.live);
        for (f.live..count) |i| f.slots.appendAssumeCapacity(@intCast(i));
        f.live = @intCast(count);
        if (track_pool) {
            try f.remap.resize(a, total);
            @memset(f.remap.items, none);
        }
        var i: usize = 0;
        while (i < f.slots.items.len) {
            var from = i;
            while (i < f.slots.items.len and f.slots.items[i] == none) {
                _ = f.slots.swapRemove(i);
                const tail = f.slots.items.len;
                if (track_pool and tail < f.pool_size) f.remap.items[from] = @intCast(tail);
                from = tail;
            }
            i += 1;
        }
        return if (track_pool) f.remap.items else &.{};
    }

    // The caller resolves final-position callbacks before actors move.
    pub fn compact(f: *Factory, a: std.mem.Allocator, actors: anytype, first: usize) !Remap {
        const items = actors.items;
        try f.remap.resize(a, items.len - first);
        try f.slots.ensureUnusedCapacity(a, items.len - f.live);
        var count = first;
        for (items[first..], f.remap.items) |*b, *index| {
            if (b.hp == 0 and b.tombstone_frames == 0) {
                index.* = none;
                continue;
            }
            index.* = @intCast(count);
            items[count] = b.*;
            count += 1;
        }
        const result = Remap{ .first = @intCast(first), .indices = f.remap.items };
        for (f.slots.items) |*slot| slot.* = result.translate(slot.*);
        for (f.live..items.len) |i| f.slots.appendAssumeCapacity(result.translate(@intCast(i)));
        f.live = @intCast(count);
        actors.items.len = count;
        return result;
    }
};

test "cloned distance triggers reuse the cached tower without sharing factory storage" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var source = Factory{};
    try source.remap.append(a, 1);
    try source.growth.create(a, 10);
    _ = source.growth.origin(10, .{ .x = 5 });
    var copy = try source.clone(a);
    try std.testing.expectEqual(0, copy.remap.capacity);
    copy.growth.compact();
    try copy.growth.create(a, 11);
    try std.testing.expectEqual(none, source.growth.entries.items[0].shot);
    try std.testing.expectEqual(@as(f32, 5), copy.growth.origin(11, .{ .x = 17 }).x);
}

test "shot factory preserves holes across append, replacement and instant emission" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f = Factory{};
    const Shot = struct { factory_slot: u32 = none };
    var shots: [4]Shot = @splat(.{});
    try f.shots(a, shots[0..2], 1, false);
    try f.shots(a, shots[0..3], 2, false);
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 2 }, f.slots.items);
    shots[1] = shots[2];
    shots[2] = .{};
    try f.shots(a, shots[0..3], 3, false);
    try std.testing.expectEqualSlices(u32, &.{ 0, none, 1, 2 }, f.slots.items);
    // A removal and a preassigned tail can leave the same dense length.
    shots[2] = .{};
    shots[3].factory_slot = try f.instant(a, shots[0..3]);
    var fork = try f.clone(a);
    try fork.shots(a, &shots, 4, false);
    try std.testing.expectEqualSlices(u32, &.{ 0, none, 1, none, 2, 3 }, fork.slots.items);
}

test "subtower filter follows a recycled projectile into the inactive suffix" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var factory = Factory{};
    const a = arena.allocator();
    const Shot = struct { factory_slot: u32 = none };
    var shots = [_]Shot{ .{}, .{}, .{} };
    try factory.shots(a, &shots, 1, false);
    try factory.carriers.append(a, .{ .owner = 1, .slot = 0, .generation = 0, .projectile = 0 });
    try factory.shots(a, shots[1..], 60, false);
    try std.testing.expectEqual(@as(u32, 2), factory.carriers.items[0].projectile);
    shots[0].factory_slot = none;
    try factory.shots(a, &shots, 61, false);
    try std.testing.expectEqual(shots[0].factory_slot, factory.carriers.items[0].projectile);
    try factory.shots(a, shots[0..2], 120, false);
    try std.testing.expectEqual(shots[0].factory_slot, factory.carriers.items[0].projectile);
}
