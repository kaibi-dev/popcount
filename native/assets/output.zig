//! Build the existing catalog input in memory. Preserve f32 values as exact
//! doubles so exported captures and direct compilation share the same digest.
const std = @import("std");
const graph = @import("graph.zig");
const Vec = @import("../core/track.zig").Vec;
const Allocator = std.mem.Allocator;
pub const Node = @import("../ingest/json.zig").Node;
pub const Text = []const u8;

pub fn object() Node {
    return .{ .v = .{ .object = .empty } };
}
pub fn array(a: Allocator) Node {
    return .{ .v = .{ .array = std.json.Array.init(a) } };
}
pub fn put(a: Allocator, to: *Node, key: Text, value: anytype) !void {
    const item = try node(a, value);
    try to.v.object.put(a, key, item.v);
}

// Object literals share a single ordered insertion loop. Runtime fields
// reuse a converter for their type, literals live in the schema itself.
const Field = struct {
    key: Text,
    offset: usize,
    convert: *const fn (Allocator, [*]const u8) Allocator.Error!Node,

    fn converter(comptime T: type, comptime literal: ?*const anyopaque) type {
        return struct {
            fn convert(a: Allocator, bytes: [*]const u8) Allocator.Error!Node {
                const ptr: *const T = if (literal) |p| @ptrCast(@alignCast(p)) else @ptrCast(@alignCast(bytes));
                return node(a, ptr.*);
            }
        };
    }

    fn schema(comptime T: type) []const Field {
        const info = @typeInfo(T).@"struct";
        var entries: [info.field_names.len]Field = undefined;
        for (&entries, info.field_names, info.field_types, info.field_attrs) |*entry, name, F, attrs| {
            entry.* = .{
                .key = name,
                .offset = if (attrs.@"comptime") 0 else @offsetOf(T, name),
                .convert = converter(F, if (attrs.@"comptime") attrs.default_value_ptr.? else null).convert,
            };
        }
        const result = entries;
        return &result;
    }
};

noinline fn insertFields(a: Allocator, to: *Node, bytes: [*]const u8, fields_: []const Field) Allocator.Error!void {
    for (fields_) |f| try put(a, to, f.key, try f.convert(a, bytes + f.offset));
}

pub fn extend(a: Allocator, to: *Node, items: anytype) !void {
    try insertFields(a, to, std.mem.asBytes(&items), comptime Field.schema(@TypeOf(items)));
}
pub fn add(a: Allocator, to: *Node, value: anytype) !void {
    try to.v.array.append((try node(a, value)).v);
}
pub fn node(a: Allocator, value: anytype) Allocator.Error!Node {
    const T = @TypeOf(value);
    if (T == graph.Value) return switch (value) {
        .none => .{},
        inline else => |v| node(a, v),
    };
    if (T == Node) return value;
    if (T == std.json.Value) return .{ .v = value };
    if (T == Vec) return node(a, [2]f32{ value.x, value.y });
    if (T == @import("spline.zig").Effect) return node(a, value.tuple());
    return .{ .v = switch (@typeInfo(T)) {
        .null => .null,
        .bool => .{ .bool = value },
        .float, .comptime_float => .{ .float = value },
        .int, .comptime_int => if (std.math.cast(i64, value)) |i| .{ .integer = i } else .{ .number_string = try std.fmt.allocPrint(a, "{d}", .{value}) },
        .@"enum", .enum_literal => .{ .string = @tagName(value) },
        .optional => if (value) |v| (try node(a, v)).v else .null,
        .pointer => |p| switch (p.size) {
            .one => if (@typeInfo(p.child) == .array) (try sequence(a, value[0..value.len], @typeInfo(p.child).array.child)).v else (try node(a, value.*)).v,
            .slice => (try sequence(a, value, p.child)).v,
            else => @compileError("Expected scalar or slice"),
        },
        .array => |t| if (t.child == u8) .{ .string = try a.dupe(u8, &value) } else (try sequence(a, &value, t.child)).v,
        .@"struct" => |t| blk: {
            if (t.is_tuple) {
                var list = try std.json.Array.initCapacity(a, t.field_names.len);
                inline for (t.field_names) |name| list.appendAssumeCapacity((try node(a, @field(value, name))).v);
                break :blk .{ .array = list };
            }
            var result = object();
            try extend(a, &result, value);
            break :blk result.v;
        },
        else => @compileError(@typeName(T)),
    } };
}
fn sequence(a: Allocator, items: anytype, comptime T: type) Allocator.Error!Node {
    if (T == u8) return .{ .v = .{ .string = items } };
    var list = try std.json.Array.initCapacity(a, items.len);
    for (items) |item| list.appendAssumeCapacity((try node(a, item)).v);
    return .{ .v = .{ .array = list } };
}

pub fn integral(n: f32) Node {
    if (@trunc(n) == n and n >= -2147483648 and n < 2147483648) return .{ .v = .{ .integer = @intFromFloat(n) } };
    return .{ .v = .{ .float = n } };
}

pub fn fields(a: Allocator, r: graph.Record, names: []const Text) !Node {
    var result = object();
    for (names) |key| {
        if (!r.has(key)) return error.MissingGameField;
        try put(a, &result, key, r.value(key));
    }
    return result;
}

pub fn kinds(a: Allocator, r: graph.Record, key: Text) !Node {
    var it = try r.children(key);
    var result = array(a);
    while (try it.next()) |child| try add(a, &result, child.kind());
    return if (result.nonempty()) result else .{};
}

pub fn update(a: Allocator, to: *Node, from: Node) !void {
    for (try from.keys()) |k| try put(a, to, k, from.get(k));
}

pub fn copy(a: Allocator, n: Node) !Node {
    var result = object();
    try update(a, &result, n);
    return result;
}
pub fn remove(n: *Node, key: Text) void {
    _ = n.v.object.orderedRemove(key);
}

/// Obtain writable views only while the backing array or object stays fixed.
pub fn rows(n: *Node, key: Text) ![]Node {
    if (n.v != .object) return error.ExpectedObject;
    const list = n.v.object.getPtr(key) orelse return &.{};
    if (list.* == .null) return &.{};
    if (list.* != .array) return error.ExpectedArray;
    return @ptrCast(list.array.items);
}
pub fn field(n: *Node, key: Text) !*Node {
    if (n.v != .object) return error.ExpectedObject;
    return @ptrCast(n.v.object.getPtr(key) orelse return error.MissingField);
}
pub fn ticks(seconds: f32, bias: f32) i32 {
    const n = seconds * 60 + bias;
    if (!(n >= -2147483648 and n < 2147483648)) return std.math.minInt(i32);
    return @intFromFloat(n);
}

pub fn truth(n: Node) bool {
    return switch (n.v) {
        .integer => |v| v != 0,
        .float => |v| v != 0,
        else => n.nonempty(),
    };
}

pub fn without(a: Allocator, values: Node, excluded: Text) !Node {
    var list = array(a);
    for (try values.list()) |v| if (!v.is(excluded)) try add(a, &list, v);
    return list;
}

pub fn append(a: Allocator, n: *Node, key: Text, value: anytype) !void {
    if (!n.has(key)) try put(a, n, key, array(a));
    try add(a, try field(n, key), value);
}

test "object tables retain literal values, dynamic values and insertion order" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var result = object();
    try extend(a, &result, .{ .first = 7, .name = "test", .last = @as(f32, 1.25) });
    try extend(a, &result, .{ .name = "changed", .flag = false });
    const bytes = try std.json.Stringify.valueAlloc(a, result.v, .{});
    try std.testing.expectEqualStrings(
        \\{"first":7,"name":"changed","last":1.25,"flag":false}
    , bytes);
}
