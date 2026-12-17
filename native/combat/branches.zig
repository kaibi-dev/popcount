//! Unfinished siblings of one damage transaction. A depth-first walk
//! keeps each child's descendants together in the final spawn order.
//! Only a split with damage to carry needs scratch storage.
const std = @import("std");
const Bloon = @import("../catalog/types/bloon.zig").Bloon;

pub const Branch = struct {
    parent: Bloon,
    layer: u32,
    damage: u32,
};

pub const Hit = struct { index: usize, damage: u32 };

pub const Work = struct {
    siblings: std.ArrayList(Branch) = .empty,
    current: ?Hit = null,

    pub fn start(work: *Work, target: usize, amount: u32) void {
        work.siblings.clearRetainingCapacity();
        work.current = .{ .index = target, .damage = amount };
    }

    pub fn take(work: *Work) ?Hit {
        defer work.current = null;
        return work.current;
    }
};
