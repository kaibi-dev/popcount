//! Small checked accessors for the capture and model export schemas.
//! Nodes borrow the input arena. No JSON survives in the simulation graph.
const std = @import("std");
const Value = std.json.Value;
const Allocator = std.mem.Allocator;
pub const Text = []const u8;
pub fn eq(a: Text, b: Text) bool {
    return std.mem.eql(u8, a, b);
}

// Keep diagnostics independent of the concrete field type. Passing type
// names as string literals specializes the entire logging path per length.
noinline fn decodeError(found: Text, expected: Text) void {
    std.log.err("Cannot decode {s} as {s}", .{ found, expected });
}

noinline fn fieldError(expected: Text, key: Text, found: Text) void {
    std.log.err("Expected {s} for field {s}, found {s}", .{ expected, key, found });
}

const Field = struct {
    key: Text,
    offset: usize,
    default: ?*const anyopaque,
    decode: *const fn (Allocator, [*]u8, ?Value, ?*const anyopaque) anyerror!void,

    fn codec(comptime T: type) type {
        return struct {
            fn decode(a: Allocator, dest: [*]u8, input: ?Value, fallback: ?*const anyopaque) anyerror!void {
                const out: *T = @ptrCast(@alignCast(dest));
                out.* = if (input) |v|
                    try (Node{ .v = v }).decode(a, T)
                else if (fallback) |ptr|
                    @as(*const T, @ptrCast(@alignCast(ptr))).*
                else
                    return error.MissingField;
            }
        };
    }

    fn schema(comptime T: type, comptime Overrides: type) []const Field {
        const info = @typeInfo(T).@"struct";
        var fields: [info.field_names.len]Field = undefined;
        var count = 0;
        for (info.field_names, info.field_types, info.field_attrs) |key, F, attrs| {
            if (@hasField(Overrides, key)) continue;
            fields[count] = .{
                .key = key,
                .offset = @offsetOf(T, key),
                .default = attrs.default_value_ptr,
                .decode = codec(F).decode,
            };
            count += 1;
        }
        const result = fields[0..count].*;
        return &result;
    }
};

pub const Node = struct {
    v: Value = .null,

    pub fn parse(a: Allocator, bytes: Text) !Node {
        return .{ .v = try std.json.parseFromSliceLeaky(Value, a, bytes, .{}) };
    }
    pub fn exists(n: Node) bool {
        return n.v != .null;
    }
    pub fn nonempty(n: Node) bool {
        return switch (n.v) {
            .null => false,
            .array => |list_| list_.items.len != 0,
            .object => |obj| obj.count() != 0,
            .string => |s| s.len != 0,
            .bool => |v| v,
            else => true,
        };
    }
    pub fn has(n: Node, key: Text) bool {
        return n.v == .object and n.v.object.contains(key);
    }
    pub fn get(n: Node, key: Text) Node {
        if (n.v != .object) return .{};
        return .{ .v = n.v.object.get(key) orelse .null };
    }
    pub fn need(n: Node, key: Text) !Node {
        const item = n.get(key);
        if (!item.exists()) return error.MissingField;
        return item;
    }
    pub fn keys(n: Node) ![]const Text {
        if (n.v != .object) return error.ExpectedObject;
        return n.v.object.keys();
    }
    pub fn list(n: Node) ![]const Node {
        if (n.v == .null) return &.{};
        if (n.v != .array) return error.ExpectedArray;
        comptime {
            std.debug.assert(@sizeOf(Node) == @sizeOf(Value) and @offsetOf(Node, "v") == 0);
        }
        return @ptrCast(n.v.array.items);
    }
    pub fn items(n: Node, key: Text) ![]const Node {
        return n.get(key).list();
    }
    pub fn at(n: Node, index: usize) !Node {
        const rows = try n.list();
        if (index >= rows.len) return error.WrongArrayLength;
        return rows[index];
    }
    pub fn string(n: Node) !Text {
        return if (n.v == .string) n.v.string else error.ExpectedString;
    }
    pub fn str(n: Node, key: Text) !Text {
        return n.get(key).string();
    }
    pub fn is(n: Node, name: Text) bool {
        return n.v == .string and eq(n.v.string, name);
    }
    pub fn hasString(n: Node, name: Text) !bool {
        for (try n.list()) |t| if (t.is(name)) return true;
        return false;
    }
    pub fn number(n: Node, comptime T: type) !T {
        const x: T = switch (@typeInfo(T)) {
            .int => if (n.v == .integer) std.math.cast(T, n.v.integer) orelse return error.OutOfRange else return error.ExpectedInteger,
            .float => switch (n.v) {
                .integer => |i| @floatFromInt(i),
                .float => |f| @floatCast(f),
                else => return error.ExpectedNumber,
            },
            else => @compileError("Expected numeric type"),
        };
        if (comptime @typeInfo(T) == .float) if (!std.math.isFinite(x)) return error.OutOfRange;
        return x;
    }
    pub fn scalar(n: Node, comptime T: type) !T {
        if (T == Text) return n.string();
        return switch (@typeInfo(T)) {
            .int, .float => n.number(T),
            .bool => if (n.v == .bool) n.v.bool else error.ExpectedBoolean,
            .@"enum" => std.meta.stringToEnum(T, try n.string()) orelse error.InvalidCode,
            .optional => |o| if (n.exists()) try n.scalar(o.child) else null,
            else => @compileError("Use decode for records and arrays"),
        };
    }
    pub fn read(n: Node, comptime T: type, key: Text) !T {
        errdefer fieldError(@typeName(T), key, @tagName(n.get(key).v));
        return n.get(key).scalar(T);
    }
    pub fn value(n: Node, comptime T: type, key: Text, default: T) !T {
        const x = n.get(key);
        return if (x.exists()) x.scalar(T) else default;
    }
    pub fn flag(n: Node, key: Text) !bool {
        return n.value(bool, key, false);
    }
    pub fn decode(n: Node, a: Allocator, comptime T: type) !T {
        errdefer decodeError(@tagName(n.v), @typeName(T));
        // Ordinary objects use the same table as record overrides. Leave
        // tuples, packed fields and custom parsers to the standard library.
        if (comptime @typeInfo(T) == .@"struct" and !@typeInfo(T).@"struct".is_tuple and
            @typeInfo(T).@"struct".layout != .@"packed" and !std.meta.hasFn(T, "jsonParseFromValue"))
        {
            if (n.v != .object) return error.UnexpectedToken;
            return n.record(a, T, .{});
        }
        return std.json.parseFromValueLeaky(T, a, n.v, .{ .ignore_unknown_fields = true });
    }
    // Convert identical fields directly. Explicit overrides hold resolved
    // references and fields whose export names or units differ.
    pub fn record(n: Node, a: Allocator, comptime T: type, overrides: anytype) !T {
        if (n.v != .object) return error.ExpectedObject;
        var out: T = undefined;
        inline for (@typeInfo(@TypeOf(overrides)).@"struct".field_names) |key| {
            if (!@hasField(T, key)) @compileError(@typeName(T) ++ " has no field " ++ key);
            @field(out, key) = @field(overrides, key);
        }
        try n.readFields(a, std.mem.asBytes(&out), comptime Field.schema(T, @TypeOf(overrides)));
        return out;
    }
    noinline fn readFields(n: Node, a: Allocator, dest: [*]u8, fields: []const Field) anyerror!void {
        for (fields) |field| try field.decode(a, dest + field.offset, n.v.object.get(field.key), field.default);
    }
    pub fn assign(n: Node, a: Allocator, out: anytype, comptime fields: anytype) !void {
        inline for (@typeInfo(@TypeOf(fields)).@"struct".field_names) |field| {
            const row = n.get(@field(fields, field));
            if (row.exists()) @field(out.*, field) = try row.decode(a, @TypeOf(@field(out.*, field)));
        }
    }
    pub fn strings(n: Node, a: Allocator) ![]const Text {
        const rows = try n.list();
        const out = try a.alloc(Text, rows.len);
        for (out, rows) |*s, q| s.* = try q.string();
        return out;
    }
};

pub fn decimal(a: Allocator, n: anytype) !Text {
    return std.fmt.allocPrint(a, "{d}", .{n});
}
pub fn point(p: Node) !@import("../core/track.zig").Vec {
    if (p.v == .object) return .{ .x = try p.read(f32, "x"), .y = try p.read(f32, "y") };
    return .{ .x = try (try p.at(0)).number(f32), .y = try (try p.at(1)).number(f32) };
}
pub fn points(a: Allocator, p: Node) ![]@import("../core/track.zig").Vec {
    const rows = try p.list();
    const out = try a.alloc(@import("../core/track.zig").Vec, rows.len);
    for (rows, out) |q, *v| v.* = try point(q);
    return out;
}

test "record tables distinguish explicit null, missing keys and overrides" {
    const Row = struct {
        required: u32,
        optional: ?u32 = 17,
        scale: f32 = 1,
    };
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const input = try Node.parse(a,
        \\{"required":3,"optional":null,"unused":true}
    );
    const decoded = try input.decode(a, Row);
    try std.testing.expectEqualDeep(Row{ .required = 3, .optional = null }, decoded);
    const empty = try Node.parse(a, "{}");
    try std.testing.expectError(error.MissingField, empty.record(a, Row, .{}));
    try std.testing.expectEqualDeep(Row{ .required = 9 }, try empty.record(a, Row, .{ .required = 9 }));
}
