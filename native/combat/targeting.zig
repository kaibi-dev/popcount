//! Path.Process builds the leading and trailing proxy on each route before
//! attacks run. A proxy points to a bloon and the segment it occupied then.
//! These indices are frame-local. They never outlive the movement compaction.
const std = @import("std");
const Path = @import("../core/track.zig").Path;
const Iterator = @import("../sim/factory.zig").Iterator;
const none = std.math.maxInt(u32);

pub const Filter = struct {
    last: bool,
    strong: bool = false,
    exclude_camo: bool,
    exclude_moab: bool,
};

const Ends = struct {
    first: u32 = none,
    last: u32 = none,
    strong: u32 = none,
};

const unrestricted = 0;
const skip_moab = 1;
const skip_camo = 2;
const Lane = [4]Ends;

pub const Frame = struct {
    lanes: []Lane,
    heads: Lane = @splat(.{}),
    count: ?usize = null,
    segments: []const @import("seeking.zig").Bracket = &.{},

    pub fn init(a: std.mem.Allocator, lanes: usize) !Frame {
        return .{ .lanes = try a.alloc(Lane, lanes) };
    }

    // Path.FindBestBloon (12adca0) compares exact distance within a lane.
    // The source has separate tables for attacks ignoring camo and blimps.
    pub fn begin(self: *Frame, comptime Bloon: type, comptime Layer: type, items: []const Bloon, factory: Iterator, layers: []const Layer, paths: []const Path) void {
        self.count = items.len;
        self.heads = @splat(.{});
        if (items.len == 0) return;
        @memset(self.lanes, @splat(.{}));
        var order = factory;
        while (order.next()) |i| {
            const b = &items[i];
            if (b.hp == 0 or b.offTrack()) continue;
            const layer = &layers[b.layer];
            const lane = &self.lanes[b.path];
            inline for (0..4) |flags| {
                if (!(flags & skip_moab != 0 and layer.moab or flags & skip_camo != 0 and layer.camo)) {
                    const ends = &lane[flags];
                    if (ends.first == none or items[ends.first].distance < b.distance) ends.first = @intCast(i);
                    if (ends.last == none or items[ends.last].distance > b.distance) ends.last = @intCast(i);
                    if (ends.strong == none or stronger(items, layers, i, ends.strong, b.distance > items[ends.strong].distance)) ends.strong = @intCast(i);
                }
            }
        }
        if (self.lanes.len == 1) {
            self.heads = self.lanes[0];
            return;
        }
        // PathManager.FindGlobalBest (12a9ea0) compares segments across
        // lanes, preserving the first path on a tie (12b8660, 12b86a0).
        for (self.lanes) |lane| {
            for (lane, &self.heads) |local, *global| {
                if (local.first != none and (global.first == none or remaining(Bloon, items, paths, local.first) < remaining(Bloon, items, paths, global.first))) global.first = local.first;
                if (local.last != none and (global.last == none or remaining(Bloon, items, paths, local.last) > remaining(Bloon, items, paths, global.last))) global.last = local.last;
                // The Strong cross-lane comparison (12b86e0) uses danger alone.
                if (local.strong != none and (global.strong == none or stronger(items, layers, local.strong, global.strong, false))) global.strong = local.strong;
            }
        }
    }

    fn stronger(items: anytype, layers: anytype, candidate: usize, current: usize, ahead: bool) bool {
        const a = layers[items[candidate].layer].danger;
        const b = layers[items[current].layer].danger;
        return a > b or (a == b and ahead);
    }

    fn remaining(comptime Bloon: type, items: []const Bloon, paths: []const Path, i: u32) f32 {
        const b = &items[i];
        const path = &paths[b.path];
        return path.remaining(path.midpoint(b.distance));
    }

    // TargetStrong.GetTarget (112fd70) asks for a First list then keeps
    // the first maximum danger. Elite and tag priorities also start at First.
    pub fn preferred(self: *const Frame, filter: Filter) u32 {
        if (self.count == null) return none;
        var flags: usize = unrestricted;
        if (filter.exclude_camo) flags |= skip_camo;
        if (filter.exclude_moab) flags |= skip_moab;
        const pair = self.heads[flags];
        if (filter.strong) return pair.strong;
        return if (filter.last) pair.last else pair.first;
    }
};
