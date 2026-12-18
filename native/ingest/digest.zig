//! Keep the original capture identity across whitespace changes, object field
//! order, Unicode escapes and alternate spellings of the same finite double.
const std = @import("std");
const json = @import("json.zig");
const Text = json.Text;
const Writer = std.Io.Writer;

fn escape(w: *Writer, code: u16) !void {
    try w.print("\\u{x:0>4}", .{code});
}

fn quoted(w: *Writer, bytes: Text) !void {
    try w.writeByte('"');
    // Most model strings are printable ASCII, including the field names.
    for (bytes) |c| {
        if (c < 32 or c >= 127 or c == '"' or c == '\\') break;
    } else {
        try w.writeAll(bytes);
        return w.writeByte('"');
    }
    var start: usize = 0;
    var it = (try std.unicode.Utf8View.init(bytes)).iterator();
    while (it.nextCodepoint()) |c| {
        if (c >= 32 and c < 127 and c != '"' and c != '\\') continue;
        try w.writeAll(bytes[start .. it.i - try std.unicode.utf8CodepointSequenceLength(c)]);
        start = it.i;
        switch (c) {
            8 => try w.writeAll("\\b"),
            9 => try w.writeAll("\\t"),
            10 => try w.writeAll("\\n"),
            12 => try w.writeAll("\\f"),
            13 => try w.writeAll("\\r"),
            '"', '\\' => {
                try w.writeByte('\\');
                try w.writeByte(@intCast(c));
            },
            else => if (c <= 0xffff) {
                try escape(w, @intCast(c));
            } else {
                try escape(w, @intCast(0xd800 + ((c - 0x10000) >> 10)));
                try escape(w, @intCast(0xdc00 + ((c - 0x10000) & 1023)));
            },
        }
    }
    try w.writeAll(bytes[start..]);
    try w.writeByte('"');
}

fn real(w: *Writer, x: f64) !void {
    if (!std.math.isFinite(x)) return error.InvalidFloat;
    const mag = @abs(x);
    if (mag == 0 or (mag >= 1e-4 and mag < 1e16)) {
        try w.print("{d}", .{x});
        if (x == @trunc(x)) try w.writeAll(".0");
        return;
    }
    var buf: [48]u8 = undefined;
    const s = try std.fmt.bufPrint(&buf, "{e}", .{x});
    const pos = std.mem.indexOfScalar(u8, s, 'e') orelse return error.InvalidFloat;
    const exponent = try std.fmt.parseInt(i16, s[pos + 1 ..], 10);
    try w.print("{s}e{c}{d:0>2}", .{ s[0..pos], @as(u8, if (exponent < 0) '-' else '+'), @abs(exponent) });
}

pub fn less(_: void, l: Text, r: Text) bool {
    return std.mem.order(u8, l, r) == .lt;
}

fn keyLess(keys: []const Text, l: usize, r: usize) bool {
    return less({}, keys[l], keys[r]);
}

fn fields(a: std.mem.Allocator, w: *Writer, obj: std.json.ObjectMap, order: []const usize, depth: u16) anyerror!void {
    const keys = obj.keys();
    const values = obj.values();
    for (order, 0..) |index, i| {
        if (i != 0) try w.writeByte(',');
        try quoted(w, keys[index]);
        try w.writeByte(':');
        try writeValue(true, a, w, values[index], depth + 1);
    }
}

// Serialize independent ranges of the model table concurrently. Only the
// caller updates SHA-256, in canonical key order regardless of completion.
const Chunk = struct {
    obj: std.json.ObjectMap,
    order: []const usize,
    output: Writer.Allocating = .init(std.heap.smp_allocator),
    result: anyerror!void = undefined,

    fn run(chunk: *Chunk) void {
        chunk.result = fields(std.heap.smp_allocator, &chunk.output.writer, chunk.obj, chunk.order, 1);
    }

    fn write(w: *Writer, obj: std.json.ObjectMap, order: []const usize) !void {
        var chunks: [8]Chunk = undefined;
        var threads: [chunks.len - 1]std.Thread = undefined;
        const count = @min(chunks.len, std.Thread.getCpuCount() catch 1);
        var spawned: usize = 0;
        for (chunks[0..count], 0..) |*chunk, i| {
            chunk.* = .{ .obj = obj, .order = order[order.len * i / count .. order.len * (i + 1) / count] };
            if (i + 1 == count) {
                chunk.run();
                break;
            }
            threads[spawned] = std.Thread.spawn(.{ .stack_size = 8 * 1024 * 1024 }, run, .{chunk}) catch {
                chunk.run();
                continue;
            };
            spawned += 1;
        }
        defer for (chunks[0..count]) |*chunk| chunk.output.deinit();
        for (threads[0..spawned]) |thread| thread.join();
        for (chunks[0..count], 0..) |*chunk, i| {
            try chunk.result;
            if (i != 0) try w.writeByte(',');
            try w.writeAll(chunk.output.written());
        }
    }
};

fn writeValue(comptime sorted: bool, a: std.mem.Allocator, w: *Writer, node: std.json.Value, depth: u16) anyerror!void {
    if (depth > 128) return error.TooDeep;
    switch (node) {
        .null => try w.writeAll("null"),
        .bool => |b| try w.writeAll(if (b) "true" else "false"),
        .string => |s| try quoted(w, s),
        .integer => |i| try w.print("{d}", .{i}),
        .float => |x| try real(w, x),
        .number_string => |s| {
            // Integer constants may use all 64 bits for masks.
            _ = try std.fmt.parseInt(u64, s, 10);
            try w.writeAll(s);
        },
        .array => |items| {
            try w.writeByte('[');
            for (items.items, 0..) |v, i| {
                if (i != 0) try w.writeByte(',');
                try writeValue(sorted, a, w, v, depth + 1);
            }
            try w.writeByte(']');
        },
        .object => |obj| {
            if (!sorted) {
                try w.writeByte('{');
                for (obj.keys(), obj.values(), 0..) |key, value, i| {
                    if (i != 0) try w.writeByte(',');
                    try quoted(w, key);
                    try w.writeByte(':');
                    try writeValue(false, a, w, value, depth + 1);
                }
                return w.writeByte('}');
            }
            var buf: [64]usize = undefined;
            const order = if (obj.count() <= buf.len) buf[0..obj.count()] else try a.alloc(usize, obj.count());
            defer if (obj.count() > buf.len) a.free(order);
            for (order, 0..) |*slot, i| slot.* = i;
            std.mem.sortUnstable(usize, order, obj.keys(), keyLess);
            try w.writeByte('{');
            if (depth == 1 and order.len >= 512) {
                try Chunk.write(w, obj, order);
            } else try fields(a, w, obj, order, depth);
            try w.writeByte('}');
        },
    }
}

pub fn exportJson(a: std.mem.Allocator, w: *Writer, n: json.Node) !void {
    try writeValue(false, a, w, n.v, 0);
    try w.writeByte('\n');
}

pub fn digest(a: std.mem.Allocator, node: json.Node) !Text {
    var buf: [16384]u8 = undefined;
    var hash = Writer.Hashing(std.crypto.hash.sha2.Sha256).init(&buf);
    try writeValue(true, a, &hash.writer, node.v, 0);
    try hash.writer.flush();
    return a.dupe(u8, &std.fmt.bytesToHex(hash.hasher.finalResult(), .lower));
}

test "parallel object digest preserves key order, escaping and separators" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var obj: std.json.ObjectMap = .empty;
    var expected = Writer.Allocating.init(a);
    try expected.writer.writeAll("{\"towers\":{");
    for (0..521) |i| {
        const key = try std.fmt.allocPrint(a, "{d:0>3}", .{520 - i});
        try obj.put(a, key, .{ .string = "a\n\xc3\xa9" });
        if (i != 0) try expected.writer.writeByte(',');
        try expected.writer.print("\"{d:0>3}\":\"a\\n\\u00e9\"", .{i});
    }
    try expected.writer.writeAll("}}");
    var root: std.json.ObjectMap = .empty;
    try root.put(a, "towers", .{ .object = obj });
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(expected.written(), &hash, .{});
    try std.testing.expectEqualStrings(&std.fmt.bytesToHex(hash, .lower), try digest(a, .{ .v = .{ .object = root } }));
}
