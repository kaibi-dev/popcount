//! The order of equidistant buckets affects which bloon spends pierce.
//! CollisionGrid.ctor (2abfcf0) inserts x then y, sorting only by squared
//! distance (1d73a30). Reproduce the dump's ArraySortHelper partitioning
//! once at compile time so the simulation does no sorting or allocation.
const std = @import("std");

pub const width = 40;
pub const height = 33;
const size = (2 * width + 1) * (2 * height + 1);
pub const Offset = struct {
    dx: i16,
    dy: i16,

    fn norm(o: Offset) i32 {
        return @as(i32, o.dx) * o.dx + @as(i32, o.dy) * o.dy;
    }
};

fn order(a: *Offset, b: *Offset) void {
    if (a.norm() > b.norm()) std.mem.swap(Offset, a, b);
}

fn arrange(q: []Offset, depth: usize) void {
    if (q.len < 2) return;
    const last = q.len - 1;
    if (q.len <= 3) {
        order(&q[0], &q[1]);
        if (q.len == 3) {
            order(&q[0], &q[2]);
            order(&q[1], &q[2]);
        }
        return;
    }
    if (q.len <= 16) {
        for (1..q.len) |i| {
            const value = q[i];
            var j = i;
            while (j > 0 and q[j - 1].norm() > value.norm()) : (j -= 1) q[j] = q[j - 1];
            q[j] = value;
        }
        return;
    }
    // The fixed 81 by 67 input never exhausts the depth budget.
    if (depth == 0) unreachable;
    const mid = last / 2;
    order(&q[0], &q[mid]);
    order(&q[0], &q[last]);
    order(&q[mid], &q[last]);
    const pivot = q[mid].norm();
    std.mem.swap(Offset, &q[mid], &q[last - 1]);
    var lo: usize = 0;
    var hi = last - 1;
    while (true) {
        lo += 1;
        while (q[lo].norm() < pivot) lo += 1;
        hi -= 1;
        while (q[hi].norm() > pivot) hi -= 1;
        if (lo >= hi) break;
        std.mem.swap(Offset, &q[lo], &q[hi]);
    }
    std.mem.swap(Offset, &q[lo], &q[last - 1]);
    arrange(q[lo + 1 ..], depth - 1);
    arrange(q[0..lo], depth - 1);
}

pub const neighbors = blk: {
    @setEvalBranchQuota(2_000_000);
    var values: [size]Offset = undefined;
    var n: usize = 0;
    var x: i16 = -width;
    while (x <= width) : (x += 1) {
        var y: i16 = -height;
        while (y <= height) : (y += 1) {
            values[n] = .{ .dx = x, .dy = y };
            n += 1;
        }
    }
    arrange(&values, 2 * @bitSizeOf(std.math.IntFittingRange(0, size)));
    break :blk values;
};
