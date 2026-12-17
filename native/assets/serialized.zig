//! Unity version 22 serialized files. Parse type trees in the metadata first,
//! then decode only requested classes. Object bytes stay in the bundle arena.
const std = @import("std");
const mem = std.mem;
const Allocator = mem.Allocator;
const src = @import("source.zig");
const Text = src.Text;
const eq = src.eq;
pub const bundle = @import("bundle.zig");
const Cursor = bundle.Cursor;
const Value = std.json.Value;

const Field = struct {
    name: Text,
    kind: Text,
    size: i32,
    aligned: bool,
    end: usize,
    children: usize,
};

const Type = struct {
    id: i32,
    fields: []const Field,
    class: Text = "",
    namespace: Text = "",
    assembly: Text = "",

    fn read(a: Allocator, c: *Cursor, managed: bool) !Type {
        const id = try c.le(i32);
        _ = try c.take(1);
        const script = try c.le(i16);
        if (id == 114 or (managed and script >= 0)) _ = try c.take(16);
        _ = try c.take(16);
        const count = try c.count(100000);
        const bytes = try c.count(16 * 1024 * 1024);
        const blob = try c.take(count * 32);
        const pool = try c.take(bytes);
        var result = Type{ .id = id, .fields = &.{} };
        if (managed) {
            result.class = try c.string();
            result.namespace = try c.string();
            result.assembly = try c.string();
        } else {
            _ = try c.take((try c.count(100000)) * 4);
        }
        if (!managed and id != 1 and id != 4 and id != 114 and id != 115 and id != 224) return result;
        if (count == 0) return error.MissingTypeTree;
        const fields = try a.alloc(Field, count);
        var parents: [128]usize = undefined;
        var level: usize = 0;
        for (fields, 0..) |*f, i| {
            const row = blob[i * 32 ..][0..32];
            const depth = row[2];
            if (depth >= parents.len or depth > level or (i != 0 and depth == 0)) return error.InvalidTypeTree;
            while (level > depth) {
                level -= 1;
                fields[parents[level]].end = i;
            }
            if (depth > 0) fields[parents[depth - 1]].children += 1;
            parents[depth] = i;
            level = depth + 1;
            f.* = .{ .kind = try symbol(pool, mem.readInt(u32, row[4..8], .little)), .name = try symbol(pool, mem.readInt(u32, row[8..12], .little)), .size = mem.readInt(i32, row[12..16], .little), .aligned = (mem.readInt(u32, row[20..24], .little) & 0x4000) != 0, .end = count, .children = 0 };
        }
        result.fields = fields;
        return result;
    }
};

pub const Object = struct {
    path: i64,
    spec: *const Type,
    bytes: Text,

    pub fn class(o: Object) i32 {
        return o.spec.id;
    }
    pub fn has(o: Object, key: Text) bool {
        var i: usize = 1;
        const fields = o.spec.fields;
        while (i < fields.len) : (i = fields[i].end) if (eq(fields[i].name, key)) return true;
        return false;
    }
};

pub const File = struct {
    objects: []const Object,
    references: []const Type,

    pub fn read(a: Allocator, data: Text) !File {
        var c = Cursor{ .data = data };
        _ = try c.take(8);
        if (try c.big(u32) != 22) return error.UnsupportedObjectVersion;
        _ = try c.take(4);
        if (try c.le(u32) != 0) return error.UnsupportedByteOrder;
        const meta = try c.big(u32);
        if (try c.big(u64) != data.len) return error.WrongFileSize;
        const offset = try c.big(u64);
        _ = try c.take(8);
        if (offset > data.len or c.pos + meta > offset) return error.InvalidDataOffset;
        c.data = c.data[0 .. c.pos + meta];
        if (!eq(try c.string(), "6000.3.28f1")) return error.UnsupportedUnityVersion;
        _ = try c.take(4);
        if (try c.le(u8) != 1) return error.MissingTypeTree;
        const types = try a.alloc(Type, try c.count(10000));
        for (types) |*t| t.* = try Type.read(a, &c, false);
        const objects = try a.alloc(Object, try c.count(500000));
        for (objects) |*o| {
            try c.pad(4);
            const path = try c.le(i64);
            const start = try c.le(u64);
            const size = try c.le(u32);
            const k = try c.le(u32);
            if (k >= types.len or start > data.len - offset) return error.InvalidObject;
            o.* = .{ .path = path, .spec = &types[k], .bytes = try Cursor.range(data, offset + start, size) };
        }
        for (0..try c.count(100000)) |_| {
            _ = try c.take(4);
            try c.pad(4);
            _ = try c.take(8);
        }
        for (0..try c.count(100000)) |_| {
            _ = try c.string();
            _ = try c.take(20);
            _ = try c.string();
        }
        const references = try a.alloc(Type, try c.count(10000));
        for (references) |*t| t.* = try Type.read(a, &c, true);
        _ = try c.string();
        if (c.pos != c.data.len) return error.UnexpectedMetadata;
        return .{ .objects = objects, .references = references };
    }

    pub fn decode(file: File, a: Allocator, o: Object) !Value {
        var decoder = Decoder{ .a = a, .input = .{ .data = o.bytes }, .refs = file.references };
        const v = try decoder.read(o.spec.fields, 0, false, false, 0);
        if (decoder.input.pos != o.bytes.len) return error.WrongObjectSize;
        return v;
    }
};

// High-bit offsets address Unity's shared table. Only scalar encodings and
// structural names used for these object classes need interpretation.
fn symbol(pool: Text, id: u32) !Text {
    if (id & 0x80000000 == 0) {
        if (id >= pool.len) return error.BadTypeString;
        var s = Cursor{ .data = pool, .pos = id };
        return s.string();
    }
    return switch (id & 0x7fffffff) {
        49 => "Array",
        55 => "Base",
        76 => "bool",
        81 => "char",
        106 => "data",
        117 => "double",
        155 => "first",
        161 => "float",
        222 => "int",
        226 => "list",
        241 => "map",
        299 => "m_Curve",
        349 => "m_Enabled",
        374 => "m_GameObject",
        387 => "m_Index",
        519 => "m_Type",
        526 => "m_Version",
        785 => "set",
        427 => "m_Name",
        490 => "m_Script",
        543 => "pair",
        778 => "second",
        789, 800 => "SInt16",
        795 => "size",
        807 => "SInt32",
        814 => "SInt64",
        821 => "SInt8",
        840 => "string",
        894 => "TypelessData",
        907, 966 => "UInt16",
        914, 934 => "UInt32",
        921, 947 => "UInt64",
        928 => "UInt8",
        981 => "vector",
        else => "",
    };
}

const Decoder = struct {
    a: Allocator,
    input: Cursor,
    refs: []const Type,
    budget: usize = 4000000,

    fn reference(d: *Decoder, object: std.json.ObjectMap) !?[]const Field {
        const typ = object.get("type") orelse return error.MissingReference;
        if (typ != .object) return error.InvalidManagedReference;
        const name = typ.object.get("class") orelse return error.InvalidManagedReference;
        const ns = typ.object.get("ns") orelse return error.InvalidManagedReference;
        const assembly = typ.object.get("asm") orelse return error.InvalidManagedReference;
        if (name != .string or ns != .string or assembly != .string) return error.InvalidManagedReference;
        if (name.string.len == 0) return null;
        for (d.refs) |t| {
            if (eq(t.class, name.string) and eq(t.namespace, ns.string) and eq(t.assembly, assembly.string)) return t.fields;
        }
        return error.UnknownManagedType;
    }

    fn read(d: *Decoder, fields: []const Field, index: usize, registry: bool, in_array: bool, depth: u32) anyerror!Value {
        if (depth > 128 or d.budget == 0 or index >= fields.len) return error.ObjectTooComplex;
        d.budget -= 1;
        const f = fields[index];
        const kind = f.kind;
        var pad = f.aligned and !in_array;
        var result: Value = undefined;
        if (eq(kind, "string")) {
            const n = try d.input.count(16 * 1024 * 1024);
            const raw = try d.input.take(n);
            if (!std.unicode.utf8ValidateSlice(raw)) return error.InvalidUnityString;
            result = .{ .string = raw };
            pad = true;
        } else if (f.children > 0 and eq(fields[index + 1].kind, "Array")) {
            const arr = fields[index + 1];
            if (arr.children != 2 or index + 3 >= arr.end) return error.InvalidArray;
            const elem = index + 3;
            const count = try d.input.count(@min(d.budget, 1000000));
            var list = try std.json.Array.initCapacity(d.a, count);
            for (0..count) |_| list.appendAssumeCapacity(try d.read(fields, elem, registry, true, depth + 1));
            result = .{ .array = list };
            pad = pad or arr.aligned or fields[elem].aligned;
        } else if (f.children > 0) {
            var object: std.json.ObjectMap = .empty;
            try object.ensureTotalCapacity(d.a, f.children);
            var k = index + 1;
            while (k < f.end) : (k = fields[k].end) {
                const child = fields[k];
                const is_registry = eq(child.kind, "ManagedReferencesRegistry");
                if (is_registry and registry) continue;
                const item = if (eq(child.kind, "ReferencedObjectData")) blk: {
                    const ref = try d.reference(object) orelse continue;
                    break :blk try d.read(ref, 0, true, false, depth + 1);
                } else try d.read(fields, k, registry or is_registry, false, depth + 1);
                if (child.name.len == 0) return error.UnknownFieldName;
                try object.put(d.a, child.name, item);
            }
            result = .{ .object = object };
        } else result = try d.leaf(f);
        if (pad) try d.input.pad(4);
        return result;
    }

    fn leaf(d: *Decoder, f: Field) !Value {
        const t = f.kind;
        const c = &d.input;
        if (eq(t, "float")) return .{ .float = @as(f32, @bitCast(try c.le(u32))) };
        if (eq(t, "double")) return .{ .float = @bitCast(try c.le(u64)) };
        if (eq(t, "bool")) return .{ .bool = try c.le(u8) != 0 };
        if (eq(t, "int") or eq(t, "SInt32")) return .{ .integer = try c.le(i32) };
        if (eq(t, "SInt64")) return .{ .integer = try c.le(i64) };
        if (eq(t, "UInt8") or eq(t, "char")) return .{ .integer = try c.le(u8) };
        if (eq(t, "SInt8")) return .{ .integer = try c.le(i8) };
        if (eq(t, "SInt16")) return .{ .integer = try c.le(i16) };
        if (eq(t, "UInt16")) return .{ .integer = try c.le(u16) };
        if (eq(t, "UInt32") or eq(t, "unsigned int")) return .{ .integer = try c.le(u32) };
        if (eq(t, "UInt64")) {
            const v = try c.le(u64);
            if (v > std.math.maxInt(i64)) return .{ .number_string = try std.fmt.allocPrint(d.a, "{d}", .{v}) };
            return .{ .integer = @intCast(v) };
        }
        if (f.size == 0) return .{ .object = .empty };
        return error.UnknownScalar;
    }
};
