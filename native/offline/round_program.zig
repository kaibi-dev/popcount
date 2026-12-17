//! Expand the same pre-round orders for the offline engine and private
//! native reference. No implicit starts for ordinary micro programs.
const std = @import("std");
const out = @import("../assets/output.zig");
const Node = out.Node;
const Allocator = std.mem.Allocator;

pub const max_steps = 16_384;

pub fn expand(a: Allocator, input: Node, first: u32, last: u32) ![]const Node {
    const orders = try (try input.need("steps")).list();
    // An empty build order still expands to one start per round. This
    // isolates spawning, movement and leakage from all weapon behavior.
    if (orders.len > max_steps) return error.InvalidPlanLength;
    const end = try input.read(u32, "startThrough");
    if (end < first or end > last or end > 10000) return error.InvalidRoundOrder;
    const count = orders.len + (end - first + 1);
    if (count > max_steps) return error.InvalidPlanLength;
    const full = try a.alloc(Node, count);
    var index: usize = 0;
    var next: usize = 0;
    var round = first;
    while (round <= end) : (round += 1) {
        while (next < orders.len) : (next += 1) {
            const order = orders[next];
            const at = try order.value(u32, "round", round);
            if (at > round) break;
            if (at < round) return error.InvalidRoundOrder;
            if (order.get("op").is("start")) return error.InvalidRoundProgram;
            for ([_][]const u8{ "delay", "frame", "timeout", "cash", "bloon", "wait_ready" }) |key| {
                if (order.has(key)) return error.InvalidRoundProgram;
            }
            full[index] = try out.copy(a, order);
            try out.put(a, &full[index], "round", round);
            index += 1;
        }
        full[index] = try out.node(a, .{ .op = "start", .round = round });
        index += 1;
    }
    if (next != orders.len) return error.InvalidRoundOrder;
    return full;
}

test "empty build orders still start each requested probe round" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const program = try Node.parse(a,
        \\{"startThrough":501,"untilIdle":true,"steps":[]}
    );
    const actions = try expand(a, program, 500, 502);
    try std.testing.expectEqual(2, actions.len);
    for (actions, 500..) |action, round| {
        try std.testing.expect(action.get("op").is("start"));
        try std.testing.expectEqual(round, try action.read(u32, "round"));
    }
    try std.testing.expectError(error.InvalidRoundOrder, expand(a, program, 502, 503));
}
