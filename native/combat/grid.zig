//! CollisionChecker.ctor (1271fd0) registers Process before MakeGrid
//! (1b48e30) registers Fill. The next pass sees the previous buckets
//! and factory order, but tests distances against current positions.
const std = @import("std");
const order = @import("neighbor_order.zig");
const Vec = @import("../core/track.zig").Vec;
const factory = @import("../sim/factory.zig");
const none = std.math.maxInt(u32);
const width = order.width;
const height = order.height;
const area = width * height;
const extent: f32 = @sqrt(@as(f32, 200));

const Bucket = struct {
    head: u32 = none,
    tail: u32 = none,
    span: i32 = 0,
};

const Entry = struct {
    actor: u32,
    slot: u32 = none,
    next: u32 = none,
};

// Constants.get_worldXMin/ZMin plus CollisionGrid's 52-unit margin.
// The native casts truncate toward zero, including at the lower edge.
fn cell(value: f32, offset: f32) i32 {
    return @intFromFloat(std.math.clamp((value + offset) / 10, -32768, 32767));
}

fn span(radius: f32) i32 {
    return @intFromFloat(@min(radius / 10 + 0.5, 65536));
}

// A query walks a prefix sorted by squared distance. Bound its reach
// from that exact prefix, including partially visited shells and ties.
const query_reach = blk: {
    @setEvalBranchQuota(20000);
    var limits: [46]i32 = undefined;
    var cursor: usize = 0;
    var largest: i32 = 0;
    for (&limits, 0..) |*limit, half| {
        const side = half * 2 + 1;
        const end = @min(side * side, order.neighbors.len);
        while (cursor < end) : (cursor += 1) {
            const d = order.neighbors[cursor];
            largest = @max(largest, @abs(d.dx), @abs(d.dy));
        }
        limit.* = largest;
    }
    break :blk limits;
};

const Bounds = struct {
    left: i32 = width,
    right: i32 = -1,
    top: i32 = height,
    bottom: i32 = -1,
};

pub const Grid = struct {
    cells: []Bucket = &.{},
    occupied: []u16 = &.{},
    count: usize = 0,
    bounds: Bounds = .{},
    entries: std.ArrayList(Entry) = .empty,

    fn init(grid: *Grid, a: std.mem.Allocator) !void {
        grid.cells = try a.alloc(Bucket, area);
        @memset(grid.cells, .{});
        grid.occupied = try a.alloc(u16, area);
    }

    pub fn clone(grid: *const Grid, a: std.mem.Allocator) !Grid {
        if (grid.count == 0) return .{};
        var copy = Grid{ .count = grid.count, .bounds = grid.bounds, .entries = try grid.entries.clone(a) };
        try copy.init(a);
        @memcpy(copy.occupied[0..grid.count], grid.occupied[0..grid.count]);
        for (grid.occupied[0..grid.count]) |i| copy.cells[i] = grid.cells[i];
        return copy;
    }

    // Preserve the pool slot when a dead actor leaves the process list.
    pub fn remap(grid: *Grid, indices: factory.Remap) void {
        if (indices.first == none) return;
        for (grid.entries.items) |*entry| entry.actor = indices.translate(entry.actor);
    }

    pub fn recycle(grid: *Grid, reuse: []const u32) void {
        if (reuse.len == 0) return;
        for (grid.entries.items) |*entry| {
            if (entry.actor == none and entry.slot < reuse.len) entry.actor = reuse[entry.slot];
        }
    }

    // CollisionGrid.Fill (2abf670) and Bucket.Add (2a86fd0). Link each
    // bucket in source order, recycling only cells occupied last frame.
    pub fn beginFill(grid: *Grid, alloc: std.mem.Allocator, capacity: usize) !void {
        for (grid.occupied[0..grid.count]) |i| grid.cells[i] = .{};
        grid.count = 0;
        grid.bounds = .{};
        grid.entries.clearRetainingCapacity();
        if (capacity == 0) return;
        if (grid.cells.len == 0) try grid.init(alloc);
        try grid.entries.ensureTotalCapacity(alloc, capacity);
    }

    pub fn add(grid: *Grid, i: u32, pos: Vec, radius: f32) void {
        grid.addSlot(i, none, pos, radius);
    }

    pub fn addSlot(grid: *Grid, i: u32, slot: u32, pos: Vec, radius: f32) void {
        // GetBucket (2abfa70) tests the linear index, not the axes.
        const flat = cell(pos.y, 168) * width + cell(pos.x, 202);
        if (flat < 0 or flat >= area) return;
        const k: u16 = @intCast(flat);
        const bucket = &grid.cells[k];
        const link: u32 = @intCast(grid.entries.items.len);
        grid.entries.appendAssumeCapacity(.{ .actor = i, .slot = slot });
        if (bucket.head == none) {
            // Derive coordinates from the accepted linear index. The
            // native grid wraps out-of-range x positions into other rows.
            const x = k % width;
            const y = k / width;
            grid.bounds.left = @min(grid.bounds.left, x);
            grid.bounds.right = @max(grid.bounds.right, x);
            grid.bounds.top = @min(grid.bounds.top, y);
            grid.bounds.bottom = @max(grid.bounds.bottom, y);
            grid.occupied[grid.count] = k;
            grid.count += 1;
            bucket.head = link;
        } else grid.entries.items[bucket.tail].next = link;
        bucket.tail = link;
        bucket.span = @max(bucket.span, span(radius));
    }

    // CollisionChecker.Process (1271b20) queries the same grid type for
    // blockers, with a 35 unit margin. Build once per bound terrain.
    pub fn blockers(a: std.mem.Allocator, circles: []const [4]f32) !Grid {
        var grid = Grid{};
        if (circles.len == 0) return grid;
        try grid.init(a);
        try grid.entries.ensureTotalCapacity(a, circles.len);
        for (circles, 0..) |c, i| grid.add(@intCast(i), .{ .x = c[0], .y = c[1] }, c[3]);
        return grid;
    }

    pub fn stops(grid: *const Grid, circles: []const [4]f32, pos: Vec, z: f32, radius: f32) bool {
        if (grid.count == 0) return false;
        var q = grid.range(pos, radius, 35, false);
        while (q.candidate()) |i| {
            const c = circles[i];
            if (z >= c[2]) continue;
            const reach = q.radius + c[3];
            if (q.covered or pos.sub(.{ .x = c[0], .y = c[1] }).len2() <= reach * reach) return true;
        }
        return false;
    }

    // CollisionState.Initialize (2ac0640), CollisionChecker.Process (1271b20).
    pub fn query(grid: *const Grid, pos: Vec, radius: f32, exclude_moab: bool, point: bool) Query {
        return grid.range(pos, radius, if (exclude_moab) 0 else 40, point);
    }

    fn range(grid: *const Grid, pos: Vec, radius: f32, margin: f32, point: bool) Query {
        const size = @min(radius, 404);
        const half: usize = @intFromFloat(@min((margin + 5 + size) / 10, 45));
        const side = half * 2 + 1;
        const x = cell(pos.x, 202);
        const y = cell(pos.y, 168);
        const r = query_reach[half];
        const b = grid.bounds;
        const outside = x + r < b.left or x - r > b.right or y + r < b.top or y - r > b.bottom;
        return .{
            .grid = grid,
            .pos = pos,
            .x = x,
            .y = y,
            .radius = size,
            .point = point,
            .span = span(size),
            .end = if (grid.count == 0 or outside) 0 else @min(side * side, order.neighbors.len),
        };
    }
};

test "MOAB exclusion changes the search before distance filtering" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var grid = Grid{};
    try grid.beginFill(arena.allocator(), 1);
    grid.add(0, .{ .x = 9 }, 5);
    var narrow = grid.query(.{ .x = 7 }, 4, true, false);
    var wide = grid.query(.{ .x = 7 }, 4, false, false);
    var threshold = grid.query(.{ .x = 7 }, 5, true, false);
    try std.testing.expect(narrow.candidate() == null);
    try std.testing.expectEqual(@as(?usize, 0), wide.candidate());
    try std.testing.expectEqual(@as(?usize, 0), threshold.candidate());
}

pub const Query = struct {
    grid: *const Grid,
    pos: Vec,
    x: i32,
    y: i32,
    radius: f32,
    point: bool,
    span: i32,
    end: usize,
    cursor: usize = 0,
    current: u32 = none,
    covered: bool = false,
    bucket: usize = 0,

    // CollisionState.MoveNext (2ac0880). Its first cell bypasses the
    // broad circle, as do fully enclosed cells. Additional blimp circles
    // still apply unless usePointCollisionWithBloons set a radius override.
    pub fn matches(q: *const Query, pos: Vec, size: f32, circles: []const [3]f32, axis: Vec) bool {
        if (!q.covered) {
            const radius = q.radius + if (q.point) @as(f32, 0) else size;
            if (pos.sub(q.pos).len2() > radius * radius) return false;
        }
        if (q.point or circles.len == 0) return true;
        for (circles) |c| {
            const radius = q.radius + c[2];
            if (pos.add(@import("seeking.zig").offset(axis, c)).sub(q.pos).len2() <= radius * radius) return true;
        }
        return false;
    }

    pub fn candidate(q: *Query) ?usize {
        while (true) {
            while (q.current != none) {
                const entry = q.grid.entries.items[q.current];
                q.current = entry.next;
                const i = entry.actor;
                if (i == none) continue;
                return i;
            }
            if (q.cursor == q.end) return null;
            const d = order.neighbors[q.cursor];
            q.cursor += 1;
            const x = q.x + d.dx;
            const y = q.y + d.dy;
            if (x < 0 or x >= width or y < 0 or y >= height) continue;
            q.bucket = @intCast(y * width + x);
            const bucket = &q.grid.cells[q.bucket];
            // Signed maximum in the original code, not absolute distance.
            if (bucket.span <= 0 or @max(d.dx, d.dy) - q.span > bucket.span) continue;
            const cx: f32 = @floatFromInt(10 * x + 5);
            const cy: f32 = @floatFromInt(10 * y + 5);
            q.covered = q.cursor == 1 or (q.pos.x - q.radius < cx - extent and cx + extent < q.pos.x + q.radius and
                q.pos.y - q.radius < cy - extent and cy + extent < q.pos.y + q.radius);
            q.current = bucket.head;
        }
    }
};
