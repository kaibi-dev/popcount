//! Decode tagged IL2CPP metadata slots in the pinned image before initialization.
//! Decompiled names are annotations only. Keep every native address intact.
const std = @import("std");
const metadata = @import("metadata.zig");
const common = @import("common.zig");
const src = @import("../assets/source.zig");
const Text = common.Text;
const get = metadata.get;
const Image = metadata.Image;
const Allocator = common.Allocator;
const first = 0x5680e50;
const end = 0x5762a88;
const Kind = enum { class, type, method, field, string, data };
const Label = struct { kind: Kind, name: Text };
pub const Counts = struct {
    class: u32 = 0,
    type: u32 = 0,
    method: u32 = 0,
    field: u32 = 0,
    string: u32 = 0,
    data: u32 = 0,
    fn add(self: *Counts, k: Kind) void {
        switch (k) {
            inline else => |v| @field(self, @tagName(v)) += 1,
        }
    }
};
const primitives = [_]Text{ "", "void", "bool", "char", "sbyte", "byte", "short", "ushort", "int", "uint", "long", "ulong", "float", "double", "string", "", "", "", "", "", "", "", "TypedReference", "", "IntPtr", "UIntPtr", "", "", "object" };
fn word(x: u8) bool {
    return std.ascii.isAlphanumeric(x) or x == '_';
}

pub const Usage = struct {
    a: Allocator,
    image: *const Image,
    blob: *const metadata.Blob,
    start: usize,
    names: []?Text,
    labels: []?Label,
    types: std.AutoHashMapUnmanaged(u64, Text) = .empty,
    instances: std.AutoHashMapUnmanaged(u64, Text) = .empty,
    counts: Counts = .{},

    pub fn init(a: Allocator, image: *const Image, blob: *const metadata.Blob) !Usage {
        const count = blob.tables[19].count;
        const reg = image.registration;
        if (reg[10] != count or reg[12] != count) return error.WrongMetadataRegistration;
        var u = Usage{ .a = a, .image = image, .blob = blob, .start = try image.offset(Image.base + first), .names = try a.alloc(?Text, count), .labels = try a.alloc(?Label, (end - first) / 8) };
        @memset(u.names, null);
        @memset(u.labels, null);
        for (0..count) |i| {
            const def = try blob.tables[19].row(i);
            if (try image.read(u32, try u.typePtr(get(u32, def, 8))) != i) return error.MismatchedNativeType;
        }
        return u;
    }
    fn name(u: *Usage, index: usize) !Text {
        if (index >= u.names.len) return error.UnknownType;
        if (u.names[index]) |s| return s;
        const n = try u.blob.typeName(u.a, @intCast(index), false);
        u.names[index] = n;
        return n;
    }
    fn typePtr(u: *Usage, index: u32) !u64 {
        const r = u.image.registration;
        if (index >= r[6]) return error.InvalidTypePointer;
        return u.image.read(u64, r[7] + 8 * index);
    }
    fn arguments(u: *Usage, index: u32) !Text {
        if (index == 0xffffffff) return "";
        const r = u.image.registration;
        if (index >= r[2]) return error.InvalidGenericInstance;
        return u.instance(try u.image.read(u64, r[3] + 8 * index));
    }
    fn instance(u: *Usage, address: u64) anyerror!Text {
        if (address == 0) return "";
        if (u.instances.get(address)) |v| return v;
        const count = try u.image.read(u64, address);
        const args = try u.image.read(u64, address + 8);
        if (count > 128) return error.InvalidGenericArguments;
        var buffer: std.Io.Writer.Allocating = .init(u.a);
        const w = &buffer.writer;
        try w.writeByte('<');
        for (0..count) |i| {
            if (i > 0) try w.writeAll(", ");
            try w.writeAll(try u.typeAt(try u.image.read(u64, args + 8 * i)));
        }
        try w.writeByte('>');
        const result = buffer.written();
        try u.instances.put(u.a, address, result);
        return result;
    }
    fn typeAt(u: *Usage, ptr: u64) anyerror!Text {
        if (u.types.get(ptr)) |v| return v;
        const value = try u.image.read(u64, ptr);
        const kind = try u.image.read(u8, ptr + 10);
        const n = if (kind < primitives.len and primitives[kind].len != 0) primitives[kind] else switch (kind) {
            17, 18 => try u.name(value),
            19, 30 => u.blob.string(get(u32, try u.blob.tables[12].row(value), 2)),
            21 => try std.fmt.allocPrint(u.a, "{s}{s}", .{ try u.typeAt(try u.image.read(u64, value)), try u.instance(try u.image.read(u64, value + 8)) }),
            15, 29 => try std.fmt.allocPrint(u.a, "{s}{s}", .{ try u.typeAt(value), if (kind == 15) @as(Text, "*") else @as(Text, "[]") }),
            20 => blk: {
                const base = try u.typeAt(try u.image.read(u64, value));
                const rank = try u.image.read(u8, value + 8);
                const commas = try u.a.alloc(u8, rank -| 1);
                @memset(commas, ',');
                break :blk try std.fmt.allocPrint(u.a, "{s}[{s}]", .{ base, commas });
            },
            else => return error.UnrecognizedType,
        };
        try u.types.put(u.a, ptr, n);
        return n;
    }
    fn withoutArity(u: *Usage, s: Text) !Text {
        if (std.mem.findScalar(u8, s, '`') == null) return s;
        var out: std.ArrayList(u8) = .empty;
        var i: usize = 0;
        while (i < s.len) {
            if (s[i] == '`') {
                var j = i + 1;
                while (j < s.len and std.ascii.isDigit(s[j])) j += 1;
                if (j > i + 1 and j < s.len and s[j] == '<') i = j;
            }
            try out.append(u.a, s[i]);
            i += 1;
        }
        return out.items;
    }
    fn describe(u: *Usage, slot: usize) !Label {
        if (u.labels[slot]) |item| return item;
        const raw = get(u64, u.image.bytes, u.start + slot * 8);
        const usage = raw >> 29;
        var index: u32 = @intCast((raw & 0x1fffffff) >> 1);
        if (raw & 1 == 0 or usage < 1 or usage > 7) return error.InvalidMetadataTag;
        const tags = [_]Kind{ .class, .type, .method, .field, .string, .method, .data };
        const kind = tags[usage - 1];
        const value = switch (kind) {
            .string => blk: {
                const strings = u.blob.tables[0].bytes;
                const from = get(u32, strings, 4 * index);
                const to = get(u32, strings, 4 * index + 4);
                break :blk try std.json.Stringify.valueAlloc(u.a, u.blob.tables[1].bytes[from..to], .{ .escape_unicode = true });
            },
            .class, .type => try u.typeAt(try u.typePtr(index)),
            .field, .data => blk: {
                const d = try u.blob.tables[22].row(index);
                const owner = u.blob.by_type.get(get(u32, d, 0)) orelse return error.UnknownFieldOwner;
                const ordinal = get(u32, d, 4);
                const t = try u.blob.tables[19].row(owner);
                if (ordinal >= get(u16, t, 62)) return error.UnknownFieldOrdinal;
                const f = try u.blob.tables[11].row(get(u32, t, 26) + ordinal);
                break :blk try std.fmt.allocPrint(u.a, "{s}.{s}", .{ try u.name(owner), u.blob.string(get(u32, f, 0)) });
            },
            .method => blk: {
                var classes: Text = "";
                var args: Text = "";
                if (usage == 6) {
                    const r = u.image.registration;
                    if (index >= r[8]) return error.InvalidMethodSpecification;
                    const addr = r[9] + 12 * index;
                    index = try u.image.read(u32, addr);
                    classes = try u.arguments(try u.image.read(u32, addr + 4));
                    args = try u.arguments(try u.image.read(u32, addr + 8));
                }
                const m = try u.blob.tables[5].row(index);
                break :blk try std.fmt.allocPrint(u.a, "{s}{s}.{s}{s}", .{ try u.name(get(u16, m, 4)), classes, u.blob.string(get(u32, m, 0)), args });
            },
        };
        const label = Label{ .kind = kind, .name = if (kind == .string) value else try u.withoutArity(value) };
        u.labels[slot] = label;
        return label;
    }
    pub fn inventory(u: *Usage) !Counts {
        var n = Counts{};
        for (0..u.labels.len) |i| n.add((try u.describe(i)).kind);
        return n;
    }
    fn prefix(s: Text) bool {
        if (src.eq(s, "DAT_") or src.eq(s, "_DAT_") or src.eq(s, "0x")) return true;
        const no_zero = std.mem.trimEnd(u8, s, "0");
        if (no_zero.len == s.len or !src.ends(no_zero, "Ram")) return false;
        for (no_zero) |ch| if (!std.ascii.isAlphabetic(ch)) return false;
        return true;
    }
    fn labelText(w: *std.Io.Writer, name_: Text) !void {
        const truncated = name_.len > 160;
        var len: usize = if (truncated) 157 else name_.len;
        if (truncated) while (len > 0 and name_[len] & 0xc0 == 0x80) {
            len -= 1;
        };
        for (name_[0..len], 0..) |ch, i| {
            if (i != 0 and ((ch == '/' and name_[i - 1] == '*') or (ch == '*' and name_[i - 1] == '/'))) try w.writeByte(' ');
            try w.writeByte(ch);
        }
        if (truncated) try w.writeAll("...");
    }
    pub fn annotate(u: *Usage, a: Allocator, data: Text) !Text {
        var buf: std.Io.Writer.Allocating = .init(a);
        const w = &buf.writer;
        var copied: usize = 0;
        var i: usize = 0;
        while (i < data.len) {
            if (!word(data[i])) {
                i += 1;
                continue;
            }
            const start = i;
            while (i < data.len and word(data[i])) i += 1;
            const token = data[start..i];
            if (token.len < 11) continue;
            const split = token.len - 9;
            if (!src.has(token[split..], "18") or !prefix(token[0..split])) continue;
            const addr = std.fmt.parseInt(u64, token[split..], 16) catch continue;
            if (addr < Image.base + first or addr >= Image.base + end or addr % 8 != 0) continue;
            const label = try u.describe((addr - Image.base - first) / 8);
            u.counts.add(label.kind);
            try w.writeAll(data[copied..i]);
            try w.print(" /* IL2CPP {s} ", .{@tagName(label.kind)});
            try labelText(w, label.name);
            try w.writeAll(" */");
            if (src.has(data[i..], " /* IL2CPP ")) {
                const tail = std.mem.sliceTo(data[i..], '\n');
                if (std.mem.find(u8, tail, "*/")) |at| i += at + 2;
            }
            copied = i;
        }
        if (copied == 0) return data;
        try w.writeAll(data[copied..]);
        return buf.written();
    }
    pub fn update(u: *Usage, c: common.Context, dir: std.Io.Dir, rva: u32) !void {
        const path = try @import("symbols.zig").fileName(c.a, rva);
        const raw = try c.read(dir, path, 16 * 1024 * 1024);
        if (raw.len == 0) return error.EmptyPseudocode;
        const labeled = try u.annotate(c.a, raw);
        if (!src.eq(raw, labeled)) try c.replace(dir, path, labeled);
    }
};
