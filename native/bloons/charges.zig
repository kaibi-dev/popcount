//! Layer counters that exist without a TimedMutator on a pooled bloon.
//! While a bloon is alive its ID survives process compaction. A destroyed
//! object instead follows the factory slot through the next flush. Normal
//! timer-backed charges remain in Active.layers.
const std = @import("std");
const Allocator = std.mem.Allocator;
const none = std.math.maxInt(u32);

const Counter = struct {
    id: u32,
    slot: u32 = none,
    spec: u32,
    remaining: u32,
    destroyed: bool = false,
};

pub const Pool = struct {
    counters: std.ArrayList(Counter) = .empty,

    // OnDestroy (12f3810) clears chargedMutators. A later Freeze.Collide
    // (fe4020) still calls AddMutatorForNumLayers (12ee900). Mutable
    // rejects a destroyed host (1275420), but the layer counter is added.
    pub fn afterDeath(self: *Pool, world: anytype, id: u32, after: []const u32) !void {
        for (after) |spec| {
            const effect = &world.data.effects[spec];
            if (!effect.cascade or effect.layers == 0 or
                (effect.kind != .FreezeModel and effect.kind != .SlowModel)) continue;
            try self.counters.append(world.alloc, .{ .id = id, .spec = spec, .remaining = effect.layers, .destroyed = true });
        }
    }

    pub fn compact(self: *Pool, world: anytype) void {
        if (self.counters.items.len == 0) return;
        var order = world.factoryOrder();
        while (order.next()) |i| {
            const b = &world.bloons.items[i];
            if (b.hp != 0 or b.tombstone_frames != 0) continue;
            var kept: usize = 0;
            for (self.counters.items) |e| {
                var c = e;
                if (c.slot == none and c.id == b.id) {
                    if (!c.destroyed) continue;
                    c.slot = order.slot;
                }
                self.counters.items[kept] = c;
                kept += 1;
            }
            self.counters.items.len = kept;
        }
    }

    pub fn recycle(self: *Pool, reuse: []const u32, size: u32) void {
        var kept: usize = 0;
        for (self.counters.items) |e| {
            var c = e;
            if (c.slot != none) {
                if (c.slot < reuse.len) c.slot = reuse[c.slot];
                if (c.slot >= size) continue;
            }
            self.counters.items[kept] = c;
            kept += 1;
        }
        self.counters.items.len = kept;
    }

    // CopyMutatorsFromBloon (12ef650) appends the parent's remaining
    // counters after the ones already on the object returned by Create.
    pub fn spawn(self: *Pool, world: anytype, index: usize, id: u32, parent: ?u32) !void {
        if (self.counters.items.len == 0) return;
        const slot = world.factory.slots.items.len + index - world.factory.live;
        for (0..self.counters.items.len) |i| {
            const c = &self.counters.items[i];
            if (c.slot == slot) {
                c.slot = none;
                c.id = id;
                c.destroyed = false;
            } else if (c.slot == none and c.id == parent and !c.destroyed) {
                try self.counters.append(world.alloc, .{ .id = id, .spec = c.spec, .remaining = c.remaining });
            }
        }
    }

    // ResetMutatorChargeCountForId (12f49a0) stops at the first name
    // match. DepleteMutatorsForNumLayers (12f0aa0) instead removes by
    // mutator identity, so two towers' Permafrosts are distinct here.
    pub fn reset(self: *Pool, world: anytype, id: u32, spec_id: u32, active: ?u32) ?u32 {
        for (self.counters.items, 0..) |*c, i| {
            if (c.slot != none or c.id != id) continue;
            const spec = &world.data.effects[c.spec];
            if (!std.mem.eql(u8, spec.name, world.data.effects[spec_id].name)) continue;
            c.remaining = spec.layers;
            if (c.spec == spec_id and active == null) {
                _ = self.counters.orderedRemove(i);
                return spec.layers;
            }
            // An inherited charge stays unchanged. A new timer with
            // the same name but a different identity has no layer limit.
            return active orelse none;
        }
        return null;
    }

    pub fn deplete(self: *Pool, alloc: Allocator, b: anytype) !void {
        var i = self.counters.items.len;
        while (i > 0) {
            i -= 1;
            const c = &self.counters.items[i];
            if (c.slot != none or c.id != b.id) continue;
            c.remaining -|= 1;
            if (c.remaining != 0) continue;
            for (b.effects, 0..) |e, j| {
                if (e.spec != c.spec) continue;
                const kept = try alloc.dupe(@TypeOf(e), b.effects);
                @memmove(kept[j..][0 .. kept.len - j - 1], kept[j + 1 ..]);
                b.effects = kept[0 .. kept.len - 1];
                _ = self.counters.orderedRemove(i);
                break;
            }
        }
    }
};
