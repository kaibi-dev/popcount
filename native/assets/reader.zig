//! Decode the pinned uncompressed sim_model text asset. Arrays of references
//! are allocated first and linked last, after the record passes have run.
const std = @import("std");
const mem = std.mem;
const src = @import("source.zig");
const graph = @import("graph.zig");
const layout = @import("layout.zig");
const Allocator = mem.Allocator;
const Text = src.Text;
const Value = graph.Value;
const Slot = graph.Slot;
pub const Layout = layout.Layout;
pub const Graph = graph.Graph;
const text_asset = "\x09\x00\x00\x00sim_model\x00\x00\x00";

pub fn load(a: Allocator, io: std.Io, game: std.Io.Dir, schema: Layout) !Graph {
    const folder = try game.openDir(io, src.bundles, .{ .iterate = true });
    defer folder.close(io);
    const data = try src.bundle(folder, io, a, "game_model_assets_all_", src.model_hash);
    const asset = mem.cut(u8, data, text_asset) orelse return error.NoSimulationModel;
    if (mem.indexOf(u8, asset[1], text_asset) != null or asset[1].len < 4) return error.InvalidSimulationModel;
    const size = mem.readInt(u32, asset[1][0..4], .little);
    if (size == 0 or size > asset[1].len - 4) return error.InvalidSimulationModel;
    var r = Reader{ .a = a, .bytes = asset[1][4..][0..size] };
    return r.decode(schema);
}

const Range = struct { start: usize, end: usize };
pub const Reader = struct {
    a: Allocator,
    bytes: Text,
    budget: usize = 12000000,

    inline fn take(r: *Reader, n: usize) !Text {
        if (n > r.bytes.len) return error.TruncatedModel;
        const result = r.bytes[0..n];
        r.bytes = r.bytes[n..];
        return result;
    }
    inline fn read(r: *Reader, comptime T: type) !T {
        const raw = try r.take(@sizeOf(T));
        return mem.readInt(T, raw[0..@sizeOf(T)], .little);
    }
    inline fn count(r: *Reader, limit: usize) !usize {
        const n = try r.read(u32);
        if (n > limit) return error.InvalidCount;
        return n;
    }
    inline fn boolean(r: *Reader) !bool {
        return switch (try r.read(u8)) {
            0 => false,
            1 => true,
            else => error.InvalidBoolean,
        };
    }
    fn string(r: *Reader) !Text {
        var size: usize = 0;
        for (0..5) |i| {
            const b = try r.read(u8);
            size |= @as(usize, b & 0x7f) << @intCast(i * 7);
            if (b < 128) {
                const s = try r.take(size);
                if (!std.unicode.utf8ValidateSlice(s)) return error.InvalidString;
                return s;
            }
        }
        return error.InvalidString;
    }
    fn cells(r: *Reader, n: usize) ![]Value {
        if (n > r.budget) return error.ModelTooLarge;
        r.budget -= n;
        return r.a.alloc(Value, n);
    }
    inline fn scalar(r: *Reader, fmt: u8) !Value {
        return switch (fmt) {
            'i' => .{ .int = try r.read(i32) },
            'H' => .{ .int = try r.read(u16) },
            'f' => .{ .float = @bitCast(try r.read(u32)) },
            '?' => .{ .boolean = try r.boolean() },
            's' => .{ .string = try r.string() },
            't' => if (try r.boolean()) .none else .{ .string = try r.string() },
            else => error.UnknownFormat,
        };
    }
    inline fn value(r: *Reader, fmt: Text) !Value {
        if (fmt.len == 0) return error.UnknownFormat;
        if (fmt.len == 1) return r.scalar(fmt[0]);
        const tuple = try r.cells(fmt.len);
        for (fmt, tuple) |k, *v| v.* = try r.scalar(k);
        return .{ .tuple = tuple };
    }
    fn allocate(r: *Reader, spec: @import("dispatch.zig").Collection, slots: []Slot, total: usize) !void {
        const kind: @FieldType(Slot, "kind") = switch (spec.kind) {
            .array => .array,
            .list => .list,
            .dictionary => .dictionary,
        };
        // Reference collections store all lengths together. Reserve one
        // contiguous block per group instead of an arena allocation per list.
        if (spec.fmt == null) {
            const lengths = try r.take(slots.len * 4);
            var cell_count: usize = 0;
            for (0..slots.len) |i| {
                const n = mem.readInt(u32, lengths[i * 4 ..][0..4], .little);
                if (n > total) return error.InvalidCount;
                if (n > r.budget - cell_count) return error.ModelTooLarge;
                cell_count += n;
            }
            var remaining = try r.cells(cell_count);
            for (slots, 0..) |*node, i| {
                const n = mem.readInt(u32, lengths[i * 4 ..][0..4], .little);
                node.* = .{ .kind = kind, .refs = true, .values = remaining[0..n] };
                remaining = remaining[n..];
            }
            return;
        }
        for (slots) |*node| {
            const items = try r.cells(try r.count(total));
            node.* = .{ .kind = kind, .values = items };
            for (items) |*v| v.* = try r.value(spec.fmt.?);
        }
    }
    fn group(r: *Reader, spec: layout.Record, range: Range, nodes: []Slot) !void {
        if (try r.read(u32) != range.start or try r.read(u32) != range.end - range.start) return error.InvalidRecordRange;
        const class = try r.a.create(graph.Class);
        class.* = try graph.Class.init(r.a, spec);
        const n = class.names.len;
        const slots = nodes[range.start..range.end];
        const storage = try r.cells(try std.math.mul(usize, slots.len, n));
        for (slots, 0..) |*node, i| node.* = .{ .kind = .record, .class = class, .values = storage[i * n ..][0..n] };
        var base: usize = 0;
        for (spec.passes) |fields| {
            for (slots) |slot| for (fields, slot.values[base..][0..fields.len]) |f, *v| {
                v.* = try r.value(f.fmt);
            };
            base += fields.len;
        }
    }
    fn link(r: *Reader, range: Range, nodes: []Slot) !void {
        if (try r.read(u32) != range.end - range.start) return error.InvalidReferenceGroup;
        for (nodes[range.start..range.end], range.start..) |slot, id| {
            if (try r.read(u32) != id) return error.UnexpectedReferenceIndex;
            if (slot.kind == .dictionary) {
                if (try r.read(u32) != slot.values.len) return error.InvalidDictionary;
                var keys: std.StringHashMapUnmanaged(void) = .empty;
                for (slot.values) |*v| {
                    const pair = try r.cells(2);
                    const key = try r.string();
                    if ((try keys.getOrPut(r.a, key)).found_existing) return error.DuplicateKey;
                    pair[0] = .{ .string = key };
                    pair[1] = .{ .int = @intCast(try r.count(nodes.len - 1)) };
                    v.* = .{ .tuple = pair };
                }
            } else for (slot.values) |*v| {
                v.* = .{ .int = @intCast(try r.count(nodes.len - 1)) };
            }
        }
    }
    pub fn decode(r: *Reader, schema: Layout) !Graph {
        const total = try r.count(1000000);
        if (total <= 1) return error.InvalidModelSize;
        const nodes = try r.a.alloc(Slot, total);
        nodes[0] = .{};
        var cursor: usize = 1;
        const sets = try r.a.alloc(Range, schema.collections.len);
        for (schema.collections, sets) |spec, *range| {
            const n = try r.count(total - cursor);
            range.* = .{ .start = cursor, .end = cursor + n };
            try r.allocate(spec, nodes[cursor..][0..n], total);
            cursor += n;
        }
        const first = cursor;
        const groups = try r.a.alloc(Range, schema.records.len);
        var types: usize = 0;
        for (groups) |*g| {
            const n = try r.count(total - cursor);
            if (n > 0) types += 1;
            g.* = .{ .start = cursor, .end = cursor + n };
            cursor += n;
        }
        if (cursor != total) return error.UnresolvedModelSlots;
        for (schema.records, groups) |spec, range| try r.group(spec, range, nodes);
        for (schema.collections, sets) |spec, range| if (spec.fmt == null) {
            try r.link(range, nodes);
        };
        const root = try r.count(nodes.len - 1);
        if (r.bytes.len != 0) return error.TrailingModelBytes;
        const g = Graph{ .nodes = nodes, .root_id = @intCast(root), .records = total - first, .types = types };
        if (!(try g.record(g.root_id)).is("GameModel")) return error.InvalidRoot;
        return g;
    }
};
