//! Path.Process builds the leading and trailing proxy on each route before
//! attacks run. A proxy points to a bloon and the segment it occupied then.
//! These indices are frame-local. They never outlive the movement compaction.
const std = @import("std");
const Path = @import("../core/track.zig").Path;
const Vec = @import("../core/track.zig").Vec;
const Cache = @import("../core/track.zig").Cache;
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

test "static range batches retain exact boundary hits and partial groups" {
    var range = Range{};
    defer range.groups.deinit(std.testing.allocator);
    try range.reset(std.testing.allocator, 5);
    try std.testing.expect(!range.overlaps(.{}, 100));
    for (0..4) |i| range.add(i, @intCast(i), .{ .x = if (i < 2) -50 else 50 }, false);
    try std.testing.expect(!range.overlaps(.{}, 47.999));
    try std.testing.expect(range.overlaps(.{}, 48));
    range.add(4, 11, .{ .y = 41 }, true);
    try std.testing.expect(!range.overlaps(.{}, 0.999));
    try std.testing.expect(range.overlaps(.{}, 1));
    try std.testing.expect(!range.overlaps(.{ .x = 200 }, 100));
    var scan = range.scan();
    try std.testing.expectEqual(@as(?u32, 11), scan.next(.{}, 1));
    try std.testing.expectEqual(null, scan.next(.{}, 1));
}

// The selector still owns visibility, ties and callbacks. Ranges use the
// same eight-wide geometry as the grid, with conservative path margins.
const Group = struct {
    circles: @import("grid.zig").HotBloons,
    actors: [8]u32,
};

pub const Range = struct {
    groups: std.ArrayList(Group) = .empty,
    enabled: bool = false,
    min: Vec = .{},
    max: Vec = .{},
    margin: f32 = 2,

    fn reset(r: *Range, a: std.mem.Allocator, count: usize) !void {
        r.groups.clearRetainingCapacity();
        try r.groups.ensureTotalCapacity(a, (count + 7) / 8);
        r.enabled = true;
        r.margin = 2;
    }

    fn add(r: *Range, n: usize, actor: u32, p: Vec, blimp: bool) void {
        const margin: f32 = if (blimp) 40 else 2;
        r.margin = @max(r.margin, margin);
        if (n == 0) {
            r.min = p;
            r.max = p;
        } else {
            r.min.x = @min(r.min.x, p.x);
            r.min.y = @min(r.min.y, p.y);
            r.max.x = @max(r.max.x, p.x);
            r.max.y = @max(r.max.y, p.y);
        }
        // Duplicate the first point in the unfilled tail lanes.
        if (n % 8 == 0) {
            r.groups.appendAssumeCapacity(.{
                .circles = .{ .x = @splat(p.x), .y = @splat(p.y), .radius = @splat(margin) },
                .actors = @splat(none),
            });
        } else {
            const group = &r.groups.items[n / 8].circles;
            group.x[n % 8] = p.x;
            group.y[n % 8] = p.y;
            group.radius[n % 8] = margin;
        }
        r.groups.items[n / 8].actors[n % 8] = actor;
    }

    // The range table only lives through the read-only prefix of the
    // weapon pass. Enumerate its surviving lanes in original factory order.
    const Scan = struct {
        groups: []const Group,
        bits: u8 = 0,

        pub fn next(it: *Scan, pos: Vec, reach: f32) ?u32 {
            while (it.groups.len != 0) {
                const group = &it.groups[0];
                if (it.bits == 0) it.bits = group.circles.overlaps(pos, reach);
                if (it.bits != 0) {
                    const actor = group.actors[@ctz(it.bits)];
                    it.bits &= it.bits - 1;
                    if (it.bits == 0) it.groups = it.groups[1..];
                    return if (actor == none) null else actor;
                }
                it.groups = it.groups[1..];
            }
            return null;
        }
    };

    pub fn scan(r: *const Range) Scan {
        return .{ .groups = r.groups.items };
    }

    pub fn overlaps(r: *const Range, pos: Vec, reach: f32) bool {
        if (r.groups.items.len == 0) return false;
        // Use the same subtraction and squared limit as selectRanked.
        // Expanding the bounds with addition can round the other way.
        const dx = std.math.clamp(pos.x, r.min.x, r.max.x) - pos.x;
        const dy = std.math.clamp(pos.y, r.min.y, r.max.y) - pos.y;
        const limit = reach + r.margin;
        if (dx * dx + dy * dy > limit * limit) return false;
        for (r.groups.items) |*group| if (group.circles.overlaps(pos, reach) != 0) return true;
        return false;
    }
};

// Static weapons query the same seven-unit path brackets every tick.
// Each bit is a conservative candidate, never a target selection. Keep
// this binding-local so moving, selling or upgrading rebuilds the table.
const Coverage = struct {
    const Masks = struct { normal: u64 = 0, blimp: u64 = 0 };
    segments: []const Masks = &.{},
    possible: u64 = 0,

    pub fn prepare(c: *Coverage, world: anytype) !void {
        const n = world.data.firing;
        if (!world.cached or world.data.paths.len != 1 or n < 2 or n > 64 or
            world.hooks != null or world.map_actor != null or world.rabbit != null or
            world.corvus != null or world.gunners.len != 0) return;
        const path = &world.data.paths[0];
        // Bound scratch space even for a custom track with a long tail.
        if (!(path.length > 0 and path.length < 7 * 4096)) return;
        for (world.cycles[0..n], world.data.weapons[0..n]) |*cycle, *w| {
            if (!cycle.ordinary or cycle.delayed != null or w.fragments.len != 0 or world.attack(w.attack).instant) return;
        }
        const masks = try world.alloc.alloc(Masks, @intFromFloat(@ceil(path.length / 7)));
        for (masks, 0..) |*mask, i| {
            mask.* = .{};
            const point = path.center(world.caches[0], @floatFromInt(i * 7));
            for (world.data.weapons[0..n], 0..) |*w, slot| {
                const reach = world.attack(w.attack).reach;
                const d = point.sub(w.pos).len2();
                const bit = @as(u64, 1) << @intCast(slot);
                if (d <= (reach + 2) * (reach + 2)) mask.normal |= bit;
                if (d <= (reach + 40) * (reach + 40)) mask.blimp |= bit;
            }
        }
        c.segments = masks;
    }

    fn include(c: *Coverage, distance: f32, blimp: bool) void {
        const segment = @trunc(distance / 7);
        if (segment < 0 or segment >= @as(f32, @floatFromInt(c.segments.len))) {
            c.possible = std.math.maxInt(u64);
            return;
        }
        const mask = c.segments[@intFromFloat(segment)];
        c.possible |= if (blimp) mask.blimp else mask.normal;
    }

    pub fn misses(c: *const Coverage, slot: u32) bool {
        return c.segments.len != 0 and c.possible & (@as(u64, 1) << @intCast(slot)) == 0;
    }
};

pub const Frame = struct {
    arctic_zones: u64 = 0,
    charges: @import("../bloons/charges.zig").Pool = .{},
    only_moabs: bool = false,
    only_camo: bool = false,
    coverage: Coverage = .{},
    lanes: []Lane,
    heads: Lane = @splat(.{}),
    count: ?usize = null,
    segments: []const @import("seeking.zig").Bracket = &.{},
    prior_order: std.ArrayList(u32) = .empty,
    zones: std.ArrayList(struct { owner: i64, slot: u32, count: u32 }) = .empty,
    range: Range = .{},

    pub fn init(a: std.mem.Allocator, lanes: usize) !Frame {
        return .{ .lanes = try a.alloc(Lane, lanes) };
    }

    // Simulation.Simulate (bf99d0) flushes the factory before collisions.
    // Keep the order of the previous Path.Process proxies until the next
    // path rebuild, even if Flush swaps a tail entry into an earlier hole.
    pub fn beforeFlush(self: *Frame, a: std.mem.Allocator, factory: Iterator) !void {
        self.prior_order.clearRetainingCapacity();
        var order = factory;
        while (order.next()) |i| try self.prior_order.append(a, i);
    }

    // Path.FindBestBloon (12adca0) compares exact distance within a lane.
    // The source has separate tables for attacks ignoring camo and blimps.
    pub fn begin(self: *Frame, comptime Bloon: type, comptime Layer: type, items: []const Bloon, factory: Iterator, layers: []const Layer, paths: []const Path, caches: []const Cache, a: std.mem.Allocator, grid: ?*@import("grid.zig").Grid) !void {
        self.count = items.len;
        self.prior_order.clearRetainingCapacity();
        self.heads = @splat(.{});
        self.range.enabled = false;
        self.only_moabs = items.len != 0;
        self.only_camo = items.len != 0;
        self.coverage.possible = 0;
        if (caches.len != 0 and self.coverage.segments.len == 0) try self.range.reset(a, items.len);
        if (items.len == 0) return;
        @memset(self.lanes, @splat(.{}));
        var order = factory;
        var n: usize = 0;
        var distinct: usize = 0;
        while (order.next()) |i| {
            const b = &items[i];
            if (b.hp == 0) continue;
            const layer = &layers[b.layer];
            if (grid) |g| g.addSlot(i, order.slot, b.pos, layer.radius);
            if (!layer.moab) self.only_moabs = false;
            if (!layer.camo) self.only_camo = false;
            if (b.offTrack()) {
                self.range.enabled = false;
                self.coverage.possible = std.math.maxInt(u64);
                continue;
            }
            if (self.coverage.segments.len != 0) {
                self.coverage.include(b.distance, layer.circles.len != 0);
            } else if (self.range.enabled) {
                self.range.add(n, i, paths[b.path].center(caches[b.path], b.distance), layer.circles.len != 0);
                n += 1;
            }
            // Path.FindBestBloon (12adca0) skips invulnerable proxies
            // without removing them from the segment or collision grid.
            if (@hasField(Bloon, "invulnerable") and b.invulnerable) continue;
            const lane = &self.lanes[b.path];
            // All filters give the same answer until a disallowed actor
            // appears. Split the proxy tables only at that first divergence.
            const flags_here = @as(usize, @intFromBool(layer.moab)) | (@as(usize, @intFromBool(layer.camo and !b.revealed)) << 1);
            const next = distinct | flags_here;
            if (next != distinct) {
                for (self.lanes) |*other| {
                    for (0..4) |f| other[f] = other[f & distinct];
                }
                distinct = next;
            }
            inline for (0..4) |flags| {
                if (flags & distinct == flags and flags & flags_here == 0) {
                    const ends = &lane[flags];
                    if (ends.first == none or items[ends.first].distance < b.distance) ends.first = @intCast(i);
                    if (ends.last == none or items[ends.last].distance > b.distance) ends.last = @intCast(i);
                    if (ends.strong == none or stronger(items, layers, i, ends.strong, b.distance > items[ends.strong].distance)) ends.strong = @intCast(i);
                }
            }
        }
        if (distinct != 3) for (self.lanes) |*lane| {
            for (0..4) |f| lane[f] = lane[f & distinct];
        };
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
