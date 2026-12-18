const Snapshot = @import("../../catalog/types/projectiles.zig").Lightning.Snapshot;
const Bloon = @import("../../catalog/types/bloon.zig").Bloon;
const std = @import("std");

// SingleEmission.Emit (f3e700) ignores the supplied collidedWith list.
// CreateSplit copies pierce and shares only the lightning reservations.
pub const Chain = struct {
    root: u32,
    reserved: std.ArrayList(u32) = .empty,

    // Lightning.Process (ff06d0) reserves layer IDs. A split reuses the
    // parent's actor ID for one branch, so only descendants created
    // after this reservation share that layer (ff02b0).
    pub fn reserve(self: *Chain, alloc: std.mem.Allocator, id: u32, next: u32) !void {
        try self.reserved.appendSlice(alloc, &.{ id, next });
    }

    pub fn contains(self: *const Chain, b: *const Bloon) bool {
        var pairs = std.mem.window(u32, self.reserved.items, 2, 2);
        while (pairs.next()) |pair| {
            if (b.id == pair[0]) return true;
            const i = std.mem.indexOfScalar(u32, b.ancestors, pair[0]) orelse continue;
            const branch = if (i + 1 < b.ancestors.len) b.ancestors[i + 1] else b.id;
            if (branch >= pair[1]) return true;
        }
        return false;
    }
};

pub const Bolt = struct {
    chain: *Chain,
    wait: u32 = 0,

    pub fn save(self: Bolt) Snapshot {
        return .{ .root = self.chain.root, .wait = self.wait, .reserved = self.chain.reserved.items };
    }

    pub fn create(alloc: std.mem.Allocator, root: u32) !Bolt {
        const chain = try alloc.create(Chain);
        chain.* = .{ .root = root };
        return .{ .chain = chain };
    }

    pub fn restore(alloc: std.mem.Allocator, groups: *std.ArrayList(*Chain), s: Snapshot) !Bolt {
        for (groups.items) |chain| {
            if (chain.root == s.root) return .{ .chain = chain, .wait = s.wait };
        }
        var result = try create(alloc, s.root);
        try result.chain.reserved.appendSlice(alloc, s.reserved);
        try groups.append(alloc, result.chain);
        result.wait = s.wait;
        return result;
    }
};

test "split lightning reserves new descendants but leaves existing siblings eligible" {
    var chain = Chain{ .root = 1 };
    defer chain.reserved.deinit(std.testing.allocator);
    try chain.reserve(std.testing.allocator, 4, 8);
    var b = Bloon{ .id = 6, .ancestors = &.{4}, .path = 0, .layer = 0, .hp = 1, .distance = 0, .pos = .{} };
    try std.testing.expect(!chain.contains(&b));
    b.id = 8;
    try std.testing.expect(chain.contains(&b));
    b.ancestors = &.{ 4, 6 };
    try std.testing.expect(!chain.contains(&b));
}
