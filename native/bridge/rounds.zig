//! Bind logical placement ordinals to the IDs produced by this private
//! simulation. No live dispatch. A reset gets a fresh mapping.
const std = @import("std");
const common = @import("common.zig");
const out = common.out;
const Node = common.Node;
const commands = @import("commands.zig");
const Session = @import("private.zig").Session;
const frames = @import("private_frames.zig");

const Order = struct { round: u32, action: Node };

fn prepare(s: *Session, input: Node) ![]const Order {
    const a = s.c.a;
    if ((try s.state.items("towers")).len != 0) return error.ExpectedEmptyMap;
    for (try input.keys()) |key| {
        if (common.eq(key, "steps") or common.eq(key, "startThrough") or common.eq(key, "untilIdle")) continue;
        return error.UnexpectedArguments;
    }
    if (!try input.flag("untilIdle")) return error.ExpectedIdleProgram;
    const rows = try @import("../offline/round_program.zig").expand(a, input, try s.round(), try s.state.read(u32, "endRound"));
    if (rows.len > 10_000) return error.InvalidActionCount;
    const orders = try a.alloc(Order, rows.len);
    var placed: u32 = 0;
    for (rows, orders) |row, *order| {
        var action = row;
        const round = try action.read(u32, "round");
        out.remove(&action, "round");
        action = try commands.immediate(a, action);
        const op = try action.read(commands.Op, "op");
        if (!commands.decision(op)) return error.UnexpectedAction;
        if (op == .place) placed += 1;
        if (action.has("id")) {
            const ordinal = try action.read(u32, "id");
            if (ordinal == 0 or ordinal > placed) return error.UnknownPlacement;
        }
        order.* = .{ .round = round, .action = action };
    }
    return orders;
}

fn identify(after: Node, known: []const ?u32, action: Node) !u32 {
    var result: ?u32 = null;
    outer: for (try after.items("towers")) |tower| {
        const id = try tower.read(u32, "id");
        for (known) |prior| if (prior == id) continue :outer;
        if (result != null or !tower.get("tower").is(try action.str("tower"))) return error.UnexpectedPurchase;
        result = id;
    }
    return result orelse error.MissingPurchase;
}

pub fn run(s: *Session, input: Node, capture: ?*frames.Capture) !Node {
    const dest = capture orelse return play(s, input, null);
    var buffer: [65536]u8 = undefined;
    var hashing: [16384]u8 = undefined;
    var file = dest.file.file.writerStreaming(s.c.io, &buffer);
    var discard = std.Io.Writer.Discarding.init(&buffer);
    const sink = if (dest.digest == null) &file.interface else &discard.writer;
    var hashed = sink.hashed(std.crypto.hash.sha2.Sha256.init(.{}), &hashing);
    var stream = frames.Stream{ .writer = &hashed.writer, .page_size = s.page_size, .remaining = s.record_limit };
    const result = try play(s, input, &stream);
    try hashed.writer.flush();
    try sink.flush();
    try dest.finish(stream.totals, hashed.hasher.finalResult());
    return result;
}

fn play(s: *Session, input: Node, stream: ?*frames.Stream) !Node {
    const a = s.c.a;
    const orders = try prepare(s, input);
    var ids: std.ArrayList(?u32) = .empty;
    var trace = try out.node(a, .{ .schema = 1, .meta = s.meta, .initial = try s.boundary(), .steps = out.array(a) });
    for (orders, 1..) |order, i| {
        if (!s.playing()) break;
        errdefer std.log.err("Private decision {d} on round {d}", .{ i, order.round });
        if (try s.round() != order.round) return error.UnexpectedRound;
        var action = order.action;
        if (action.has("id")) {
            const ordinal = try action.read(u32, "id");
            const id = ids.items[ordinal - 1] orelse return error.SoldTower;
            try out.put(a, &action, "id", id);
            if (action.get("op").is("sell")) ids.items[ordinal - 1] = null;
        }
        if (stream != null and action.get("op").is("start")) {
            try s.traceRound(action, stream.?);
        } else try s.step(action);
        const after = try s.boundary();
        if (action.get("op").is("place")) try ids.append(a, try identify(after, ids.items, action));
        try out.append(a, &trace, "steps", .{ .action = action, .after = after });
    }
    return trace;
}
