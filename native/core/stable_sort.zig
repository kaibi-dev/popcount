//! Stable in-place merge sort. Keep the comparator typed and avoid a full
//! block-sort specialization and scratch buffer for every record type.
const std = @import("std");

pub fn sort(
    comptime T: type,
    items: []T,
    ctx: anytype,
    comptime less: fn (@TypeOf(ctx), T, T) bool,
) void {
    if (items.len <= 16) return std.sort.insertion(T, items, ctx, less);
    const mid = items.len / 2;
    sort(T, items[0..mid], ctx, less);
    sort(T, items[mid..], ctx, less);
    merge(T, items, mid, ctx, less);
}

fn merge(comptime T: type, items: []T, mid: usize, ctx: anytype, comptime less: fn (@TypeOf(ctx), T, T) bool) void {
    if (mid == 0 or mid == items.len or !less(ctx, items[mid], items[mid - 1])) return;
    // Move only strictly smaller right-hand entries before the pivot.
    // The pivot is now final, and each remaining left run is at most half as long.
    const left = mid / 2;
    var low = mid;
    var high = items.len;
    while (low < high) {
        const i = low + (high - low) / 2;
        if (less(ctx, items[i], items[left])) low = i + 1 else high = i;
    }
    if (low != mid) std.mem.rotate(T, items[left..low], mid - left);
    const pivot = left + (low - mid);
    merge(T, items[0..pivot], left, ctx, less);
    merge(T, items[pivot + 1 ..], mid - left - 1, ctx, less);
}

test "stable order across unequal runs and repeated keys" {
    const Entry = struct {
        key: usize,
        index: usize,

        fn less(_: void, a: @This(), b: @This()) bool {
            return a.key < b.key;
        }
    };
    var items: [513]Entry = undefined;
    for ([_]usize{ 0, 1, 16, 17, 32, 127, 513 }) |n| {
        for (items[0..n], 0..) |*item, i| item.* = .{ .key = (n - i) % 13, .index = i };
        sort(Entry, items[0..n], {}, Entry.less);
        for (items[0..n], 0..) |item, i| {
            if (i == 0) continue;
            const prev = items[i - 1];
            try std.testing.expect(prev.key < item.key or (prev.key == item.key and prev.index < item.index));
        }
    }
}
