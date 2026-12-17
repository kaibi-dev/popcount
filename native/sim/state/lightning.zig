const Snapshot = @import("../../catalog/types/projectiles.zig").Lightning.Snapshot;
const Bloon = @import("../../catalog/types/bloon.zig").Bloon;
const std = @import("std");

// SingleEmission.Emit (f3e700) ignores the supplied collidedWith list.
// CreateSplit copies pierce and shares only the lightning reservations.
pub const Chain = struct {
    root: u32,
    reserved: std.ArrayList(u32) = .empty,

    pub fn contains(self: *const Chain, b: *const Bloon) bool {
        for (self.reserved.items) |id| {
            if (b.id == id or std.mem.indexOfScalar(u32, b.ancestors, id) != null) return true;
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
