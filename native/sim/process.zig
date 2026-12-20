//! Weapon slots are grouped by owner for binding. Simulation.Simulate
//! (bf99d0) instead visits registered objects in order, and FlushProcessList
//! (bf18c0) removes destroyed entries. A new secondary can follow an older
//! attack on a different tower even when its owner's slot comes first.
const std = @import("std");

const Allocator = std.mem.Allocator;
const none = std.math.maxInt(u32);

// Tower and FighterMovement use separate factories. Only their
// unreset counters survive destruction. Reproduce the inactive suffix
// with the same tail swaps and periodic trimming as the live factories.
pub const Retired = struct {
    values: []const u64,
    factory: @import("factory.zig").Factory,
    spawned: u32 = 0,

    pub fn init(a: Allocator, tick: u32, values: []const u64) !Retired {
        var result = Retired{ .values = values, .factory = .{
            .epoch = tick / 60,
            .previous_live = @intCast(values.len),
        } };
        try result.factory.slots.appendNTimes(a, none, values.len);
        return result;
    }

    fn clone(p: *const Retired, a: Allocator) !Retired {
        return .{ .values = try a.dupe(u64, p.values), .factory = try p.factory.clone(a), .spawned = p.spawned };
    }

    // A delayed sacrifice retires another batch before the inactive
    // suffix from the first one has necessarily been trimmed away.
    pub fn retireMore(p: *Retired, a: Allocator, tick: u32, values: []const u64) !void {
        try p.advance(a, tick);
        var next = try Retired.init(a, tick, values);
        if (p.spawned < p.factory.pool_size) {
            const free = p.values[p.spawned..p.factory.pool_size];
            next.values = try std.mem.concat(a, u64, &.{ values, free });
            next.factory.pool_size = @intCast(next.values.len);
        }
        p.* = next;
    }

    fn advance(p: *Retired, a: Allocator, tick: u32) !void {
        const f = &p.factory;
        while (f.epoch < tick / 60) {
            const reuse = try f.begin(a, (f.epoch + 1) * 60, p.spawned);
            if (reuse.len != 0) {
                const next = try a.alloc(u64, f.pool_size);
                @memset(next, 0);
                // Flush (1eaaa50) remaps destroyed live slots only.
                // Already inactive objects keep their indices until trimmed.
                for (p.values, 0..) |value, i| {
                    const slot = if (i < reuse.len) reuse[i] else i;
                    if (slot < next.len) next[slot] = value;
                }
                p.values = next;
            }
            if (f.pool_size <= p.spawned) break;
        }
    }

    pub fn take(p: *Retired, a: Allocator, tick: u32) !?u64 {
        try p.advance(a, tick);
        // Before the first flush the newly destroyed objects are still
        // in the live prefix and cannot be reused by Factory.Create.
        const slot = p.factory.slots.items.len - p.factory.live + p.spawned;
        defer p.spawned += 1;
        return if (slot < p.factory.pool_size) p.values[slot] else null;
    }
};

pub const RetiredFighters = struct {
    owner: i64,
    towers: Retired,
    pilots: Retired,

    fn clone(group: *const RetiredFighters, a: Allocator) !*RetiredFighters {
        const copy = try a.create(RetiredFighters);
        copy.* = .{ .owner = group.owner, .towers = try group.towers.clone(a), .pilots = try group.pilots.clone(a) };
        return copy;
    }
};

pub const Entry = union(enum) {
    bloon: u32,
    shot: u32,
    sentry: u32,
    child_weapon: u32,
    fighter_movement: u32,
    suction: u32,
    wind: u32,
    galvanized: struct { bloon: u32, until: u32, created: u32 },
    glide: u32,
    trance: u32,
    // Keep every entry at 16 bytes, including the uncommon timer payload.
    timed_effect: struct { bloon: u32, order: u64 align(4) },
};

const SlowZone = struct { zone: @import("../catalog/model.zig").Zone, cleared: bool = false };

pub const ProcessList = struct {
    alloc: Allocator,
    active: std.ArrayList(Entry) = .empty,
    pending: std.ArrayList(Entry) = .empty,
    locked: bool = false,
    effect_order: u64 = 0,
    forest_order: Effects(std.ArrayList(u32)) = .{},
    forest_members: std.AutoHashMapUnmanaged(u64, void) = .empty,
    forest_exits: std.ArrayList(struct { slot: u32, effect: u32 }) = .empty,
    magnets: Effects(@import("../core/track.zig").Vec) = .{},
    chill_costs: Effects(struct { cost: f32, duration: u32 }) = .{},
    winds: Effects(@import("../catalog/types/impact.zig").Wind) = .{},
    outside_track: std.ArrayList(u32) = .empty,
    track_splits: bool = false,
    splits: Effects(struct { first: u32, end: u32 }) = .{},
    orphan_lifts: Effects(u32) = .{},
    squeeze_immunity: Effects(u32) = .{},
    necro_zone: Effects(void) = .{},
    prince_bonus: ?struct { owner: i64, rbe: u32 } = null,
    retired_fighters: ?*RetiredFighters = null,
    slow_zones: Effects(std.ArrayList(SlowZone)) = .{},
    // These are derived from each world's storage, including after a clone.
    bloons: Index = .{},
    shots: Index = .{},

    // Keep sequential IDs scattered: long clusters also slow down deletion.
    // With no displaced keys, even stale process handles take one slot read.
    const Index = struct {
        const Slot = struct { id: u32 = 0, pos: u32 = none };
        slots: []Slot = &.{},
        count: usize = 0,
        duplicates: bool = false,
        displaced: usize = 0,

        inline fn home(id: u32, mask: usize) usize {
            return ((id ^ (id >> 16)) *% 0x9e3779b9) & mask;
        }

        inline fn locate(self: *const Index, id: u32) usize {
            const mask = self.slots.len - 1;
            var i = home(id, mask);
            while (self.slots[i].pos != none and self.slots[i].id != id) i = (i + 1) & mask;
            return i;
        }

        pub inline fn get(self: *const Index, id: u32) ?u32 {
            if (self.count == 0) return null;
            const cell = self.slots[home(id, self.slots.len - 1)];
            if (cell.id == id) return if (cell.pos == none) null else cell.pos;
            if (self.displaced == 0 or cell.pos == none) return null;
            const pos = self.slots[self.locate(id)].pos;
            return if (pos == none) null else pos;
        }

        fn grow(self: *Index, a: Allocator) !void {
            const old = self.slots;
            self.slots = try a.alloc(Slot, @max(32, old.len * 2));
            @memset(self.slots, .{});
            self.displaced = 0;
            for (old) |cell| if (cell.pos != none) {
                const i = self.locate(cell.id);
                self.displaced += @intFromBool(i != home(cell.id, self.slots.len - 1));
                self.slots[i] = cell;
            };
            a.free(old);
        }

        pub fn put(self: *Index, a: Allocator, id: u32, pos: usize) !void {
            if (self.count >= self.slots.len / 2) try self.grow(a);
            const i = self.locate(id);
            const cell = &self.slots[i];
            if (cell.pos == none) {
                self.count += 1;
                self.displaced += @intFromBool(i != home(id, self.slots.len - 1));
            } else self.duplicates = true;
            cell.* = .{ .id = id, .pos = @intCast(pos) };
        }

        pub fn move(self: *Index, id: u32, pos: usize) void {
            const cell = &self.slots[self.locate(id)];
            std.debug.assert(cell.pos != none);
            cell.pos = @intCast(pos);
        }

        pub fn remove(self: *Index, id: u32) void {
            if (self.count == 0) return;
            const mask = self.slots.len - 1;
            var hole = self.locate(id);
            if (self.slots[hole].pos == none) return;
            self.count -= 1;
            if (self.displaced == 0) {
                self.slots[hole].pos = none;
                return;
            }
            self.displaced -= @intFromBool(hole != home(id, mask));
            // Shift only keys whose probe crossed the hole. Bounded load
            // ensures we find an empty cell even after repeated turnover.
            var i = (hole + 1) & mask;
            while (self.slots[i].pos != none) : (i = (i + 1) & mask) {
                const start = home(self.slots[i].id, mask);
                if (((hole -% start) & mask) >= ((i -% start) & mask)) continue;
                self.displaced -= @intFromBool(hole == start);
                self.slots[hole] = self.slots[i];
                hole = i;
            }
            self.slots[hole].pos = none;
        }

        pub fn reset(self: *Index, a: Allocator, items: anytype) !void {
            @memset(self.slots, .{});
            self.count = 0;
            self.displaced = 0;
            self.duplicates = false;
            for (items, 0..) |*item, i| try self.put(a, item.id, i);
        }
    };

    // Effects are uncommon. Only their owners pay for a payload, and the
    // active registration order lives in the process list, not this array.
    fn Effects(comptime T: type) type {
        return struct {
            const Self = @This();
            const Item = struct { id: u32, value: T };
            index: Index = .{},
            entries: std.ArrayList(Item) = .empty,

            pub fn getPtr(self: *const Self, id: u32) ?*T {
                return &self.entries.items[self.index.get(id) orelse return null].value;
            }

            pub fn get(self: *const Self, id: u32) ?T {
                return (self.getPtr(id) orelse return null).*;
            }

            pub fn contains(self: *const Self, id: u32) bool {
                return self.index.get(id) != null;
            }

            pub fn put(self: *Self, a: Allocator, id: u32, value: T) !void {
                if (self.getPtr(id)) |prior| {
                    prior.* = value;
                    return;
                }
                try self.entries.ensureUnusedCapacity(a, 1);
                try self.index.put(a, id, self.entries.items.len);
                self.entries.appendAssumeCapacity(.{ .id = id, .value = value });
            }

            pub fn remove(self: *Self, id: u32) ?T {
                const i = self.index.get(id) orelse return null;
                self.index.remove(id);
                const item = self.entries.swapRemove(i);
                if (i < self.entries.items.len) self.index.move(self.entries.items[i].id, i);
                return item.value;
            }

            fn clone(self: *const Self, a: Allocator) !Self {
                var copy = Self{ .entries = try self.entries.clone(a) };
                try copy.index.reset(a, copy.entries.items);
                return copy;
            }
        };
    }

    pub fn clone(list: *const ProcessList, a: Allocator) !ProcessList {
        const forest_order = try list.forest_order.clone(a);
        for (forest_order.entries.items) |*item| item.value = try item.value.clone(a);
        const zones = try list.slow_zones.clone(a);
        for (zones.entries.items) |*item| item.value = try item.value.clone(a);
        return .{
            .alloc = a,
            .active = try list.active.clone(a),
            .pending = try list.pending.clone(a),
            .locked = list.locked,
            .effect_order = list.effect_order,
            .winds = try list.winds.clone(a),
            .forest_order = forest_order,
            .forest_members = try list.forest_members.clone(a),
            .forest_exits = try list.forest_exits.clone(a),
            .magnets = try list.magnets.clone(a),
            .chill_costs = try list.chill_costs.clone(a),
            .outside_track = try list.outside_track.clone(a),
            .track_splits = list.track_splits,
            .splits = try list.splits.clone(a),
            .orphan_lifts = try list.orphan_lifts.clone(a),
            .squeeze_immunity = try list.squeeze_immunity.clone(a),
            .necro_zone = try list.necro_zone.clone(a),
            .prince_bonus = list.prince_bonus,
            .retired_fighters = if (list.retired_fighters) |p| try p.clone(a) else null,
            .slow_zones = zones,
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

    pub inline fn unlock(list: *ProcessList) !void {
        std.debug.assert(list.locked);
        if (list.pending.items.len != 0) {
            try list.active.appendSlice(list.alloc, list.pending.items);
            list.pending.clearRetainingCapacity();
        }
        list.locked = false;
    }

    pub fn registerEffect(list: *ProcessList, id: u32) !u64 {
        if (list.effect_order == std.math.maxInt(u64)) return error.TooManyEffects;
        list.effect_order += 1;
        try list.register(.{ .timed_effect = .{ .bloon = id, .order = list.effect_order } });
        return list.effect_order;
    }

    // CopyMutatorsFrom (1275fb0) installs effects in sorted order.
    // Wind already has its delegate by the time the sibling's timers
    // are published. Move it past each timer that sorts ahead of it.
    pub fn registerCopiedEffect(list: *ProcessList, id: u32, before_wind: bool) !u64 {
        const order = try list.registerEffect(id);
        if (!before_wind) return order;
        const items = if (list.locked) list.pending.items else list.active.items;
        if (items.len >= 2) {
            const previous = &items[items.len - 2];
            if (previous.* == .wind and previous.wind == id)
                std.mem.swap(Entry, previous, &items[items.len - 1]);
        }
        return order;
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

    pub fn registerBloon(list: *ProcessList, id: u32, index: usize) !void {
        try list.bloons.put(list.alloc, id, index);
        try list.register(.{ .bloon = id });
    }

    pub fn indexBloons(list: *ProcessList, items: anytype) !void {
        try list.bloons.reset(list.alloc, items);
    }

    // Traps, storm pulses and round transitions can truncate storage
    // outside normal compaction. Check before appending or dispatching.
    pub fn syncShots(list: *ProcessList, items: anytype) !void {
        if (list.shots.duplicates or list.shots.count != items.len) try list.shots.reset(list.alloc, items);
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
        try list.syncShots(world.shots.items);
        var kept: usize = 0;
        var sentry: usize = 0;
        for (list.active.items, 0..) |entry, read| {
            switch (entry) {
                .bloon => |id| if (list.bloons.get(id) == null) {
                    _ = list.splits.remove(id);
                    _ = list.magnets.remove(id);
                    _ = list.chill_costs.remove(id);
                    if (list.forest_order.remove(id)) |items| {
                        var order = items;
                        order.deinit(list.alloc);
                    }
                    _ = list.orphan_lifts.remove(id);
                    _ = list.squeeze_immunity.remove(id);
                    _ = list.necro_zone.remove(id);
                    if (list.slow_zones.remove(id)) |removed| {
                        var zones = removed;
                        zones.deinit(list.alloc);
                    }
                    continue;
                },
                .shot => |id| if (list.shots.get(id) == null) {
                    for (world.created.items) |*shot| {
                        if (shot.id == id) break;
                    } else continue;
                },
                .suction => |id| {
                    const i = list.bloons.get(id) orelse continue;
                    if (world.bloons.items[i].held_by == none) continue;
                },
                .glide, .trance => |id| if (id == none or list.bloons.get(id) == null) continue,
                .wind => |id| {
                    if (id == none) continue;
                    if (list.bloons.get(id) == null) {
                        _ = list.winds.remove(id);
                        continue;
                    }
                },
                .sentry => |id| _ = sentryIndex(world.sentries.items, &sentry, id) orelse continue,
                .child_weapon, .fighter_movement => |slot| if (slot == none) continue,
                .galvanized => |zone| {
                    const i = list.bloons.get(zone.bloon) orelse continue;
                    const sky = world.bloons.items[i].sky;
                    if (sky.len == 0 or sky[0].charge.until != zone.until or zone.until <= world.clock) continue;
                },
                .timed_effect => |timer| {
                    const i = list.bloons.get(timer.bloon) orelse continue;
                    for (world.bloons.items[i].effects) |e| {
                        if (e.registration.order == timer.order) break;
                    } else continue;
                },
            }
            if (kept != read) list.active.items[kept] = entry;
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
        for (bloons) |*b| {
            if (b.held_by != none) try list.register(.{ .suction = b.id });
            if (b.trance != null) try list.register(.{ .trance = b.id });
        }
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

    // ActivateAttack.Initialise (112a410) attaches weapons with the tower.
    // AddProcess (1129860) unpauses those attacks in their original order.
    pub fn includeActivated(order: *Order, a: Allocator, weapons: anytype, early: u32) !void {
        if (early == 0) return;
        var len = order.slots.len;
        const slots = try a.alloc(u32, len + early);
        @memcpy(slots[0..len], order.slots);
        for (weapons[0..early], 0..) |w, i| {
            var at = len;
            while (at > 0 and weapons[slots[at - 1]].owner != w.owner) at -= 1;
            if (at == 0) at = len;
            std.mem.copyBackwards(u32, slots[at + 1 .. len + 1], slots[at..len]);
            slots[at] = @intCast(i);
            len += 1;
        }
        a.free(order.slots);
        order.slots = slots;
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

test "process IDs survive ring collisions, growth and sparse imports" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var index = ProcessList.Index{};
    try index.put(a, 0, 0);
    try index.put(a, 256, 1);
    try index.put(a, none, 2);
    for (1..150) |i| try index.put(a, @intCast(i), i + 2);
    index.remove(0);
    index.move(256, 7);
    try std.testing.expectEqual(null, index.get(0));
    try std.testing.expectEqual(7, index.get(256).?);
    try std.testing.expectEqual(2, index.get(none).?);
    index.remove(256);
    try std.testing.expectEqual(null, index.get(256));
    try index.put(a, 512, 4);
    try std.testing.expectEqual(null, index.get(0));
    try std.testing.expectEqual(4, index.get(512).?);
}

test "shot index refreshes on external compaction and preserves last duplicate" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var list = ProcessList{ .alloc = arena.allocator() };
    const items = [_]struct { id: u32 }{ .{ .id = 5 }, .{ .id = 5 }, .{ .id = 9000 } };
    try list.syncShots(&items);
    try std.testing.expectEqual(1, list.shots.get(5).?);
    try list.syncShots(items[1..]);
    try std.testing.expectEqual(0, list.shots.get(5).?);
    try std.testing.expectEqual(1, list.shots.get(9000).?);
    try list.syncShots(items[2..]);
    try std.testing.expectEqual(null, list.shots.get(5));
}

test "sparse effect IDs survive wrapped clusters, swap removal and cloning" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var effects = ProcessList.Effects(u32){};
    for (0..120) |i| try effects.put(a, @intCast(i * 256 + 7), @intCast(i));
    var copy = try effects.clone(a);
    for (0..120) |i| {
        const id: u32 = @intCast(i * 256 + 7);
        if (i % 3 == 1) try std.testing.expectEqual(i, copy.remove(id).?);
    }
    for (0..120) |i| {
        const id: u32 = @intCast(i * 256 + 7);
        try std.testing.expectEqual(i, effects.get(id).?);
        if (i % 3 == 1) {
            try std.testing.expect(!copy.contains(id));
        } else try std.testing.expectEqual(i, copy.get(id).?);
    }
}

test "a second sacrifice retains the unused suffix through the next factory flush" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var towers = try Retired.init(a, 1, &.{ 10, 20, 30, 40 });
    try towers.retireMore(a, 179, &.{ 50, 60 });
    try std.testing.expectEqual(@as(?u64, 60), try towers.take(a, 180));
    try std.testing.expectEqual(@as(?u64, 50), try towers.take(a, 180));
    try std.testing.expectEqual(@as(?u64, 20), try towers.take(a, 180));
    try std.testing.expectEqual(@as(?u64, null), try towers.take(a, 180));
}

test "a carrier reuses tower and pilot counters from separate retired slots" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var towers = try Retired.init(a, 3, &.{ 10, 20, 30, 40, 50 });
    var pilots = try Retired.init(a, 3, &.{ 1, 2, 3 });
    try std.testing.expectEqual(@as(?u64, null), try towers.take(a, 5));
    try std.testing.expectEqual(@as(?u64, null), try pilots.take(a, 5));
    var fork = try pilots.clone(a);
    try std.testing.expectEqual(@as(?u64, 30), try towers.take(a, 125));
    try std.testing.expectEqual(@as(?u64, 3), try pilots.take(a, 125));
    try std.testing.expectEqual(@as(?u64, 3), try fork.take(a, 125));
    try std.testing.expectEqual(@as(?u64, null), try towers.take(a, 241));
    try std.testing.expectEqual(@as(?u64, null), try pilots.take(a, 241));
}
