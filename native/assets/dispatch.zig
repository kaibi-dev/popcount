//! GameModelLoader.Load is truncated in the ISIL listing. Resolve each E8
//! call against its declaration, check the known prefix, and require one
//! distinct setter per allocated record group before decoding any fields.
const std = @import("std");
const src = @import("source.zig");
const mem = std.mem;
const Text = src.Text;
const Allocator = mem.Allocator;
const eq = src.eq;
const has = src.has;

pub const Collection = struct { kind: enum { array, list, dictionary }, fmt: ?Text = null };
pub const Body = struct { base: ?Text = null, reads: Text = "", path: ?Text = null };
const Address = struct { rva: u32, offset: u32, len: u32 };

pub const Dispatch = struct {
    a: Allocator,
    functions: std.AutoHashMapUnmanaged(u32, Text) = .empty,
    methods: std.StringHashMapUnmanaged(Text) = .empty,
    readers: std.StringHashMapUnmanaged(Body) = .empty,
    collections: std.ArrayList(Collection) = .empty,
    prefix: std.ArrayList(Text) = .empty,
    total: usize = 0,
    load: ?Address = null,

    pub fn recover(a: Allocator, files: std.Io.Dir, dump: std.Io.Dir, io: std.Io) !Dispatch {
        var code = Dispatch{ .a = a };
        const listing = try src.text(dump, io, a, "raw/cpp2il_isil/IsilDump/Assembly-CSharp/GameModelLoader.txt");
        const cs = try src.text(files, io, a, "GameModelLoader.cs");
        try code.addresses(cs);
        try code.decompile(listing);
        try code.allocation(code.methods.get("Load") orelse return error.NoLoaderMethod);
        if (code.total != 1028 or code.collections.items.len != 61 or code.prefix.items.len < 2 or !eq(code.prefix.items[0], "GameModel")) return error.InvalidAllocationTable;
        return code;
    }

    fn addresses(code: *Dispatch, cs: Text) !void {
        var lines = mem.splitScalar(u8, cs, '\n');
        while (lines.next()) |line| {
            const meta = mem.cut(u8, line, "[Address(RVA = \"") orelse continue;
            var fields = mem.splitScalar(u8, meta[1], '"');
            const rva = try std.fmt.parseInt(u32, fields.next() orelse return error.NoAddress, 0);
            _ = fields.next();
            const offset = try std.fmt.parseInt(u32, fields.next() orelse return error.NoOffset, 0);
            _ = fields.next();
            const len = try std.fmt.parseInt(u32, fields.next() orelse return error.NoMethodLength, 0);
            const signature = lines.next() orelse return error.NoMethodName;
            const decl = mem.cutScalar(u8, signature, '(') orelse continue;
            const signature_base = if (mem.cutScalar(u8, decl[0], '<')) |parts| parts[0] else decl[0];
            const pair = mem.cutScalarLast(u8, signature_base, ' ') orelse continue;
            const name = pair[1];
            if (eq(name, "Load")) code.load = .{ .rva = rva, .offset = offset, .len = len };
            try code.functions.put(code.a, rva, name);
        }
    }

    fn decompile(code: *Dispatch, listing: Text) !void {
        var methods = mem.splitSequence(u8, listing, "Method: ");
        _ = methods.next();
        while (methods.next()) |part| {
            const sig = mem.cutScalar(u8, part, '(') orelse return error.NoMethodName;
            const pair = mem.cutScalarLast(u8, sig[0], ' ') orelse return error.NoMethodName;
            const body = mem.cut(u8, sig[1], "ISIL:") orelse return error.NoIntermediateListing;
            try code.methods.put(code.a, pair[1], body[1]);
            if (setter(pair[1])) |name| try code.readers.put(code.a, name, try reader(code.a, name, body[1]));
        }
    }

    fn allocation(code: *Dispatch, body: Text) !void {
        const start = mem.cut(u8, body, "Call \"SzArrayNew\"") orelse return error.NoAllocation;
        var lines = mem.splitScalar(u8, start[1], '\n');
        while (lines.next()) |line| {
            const call = mem.cut(u8, line, " Call ") orelse continue;
            const name = code.callName(call[1]) orelse continue;
            if (setter(name)) |kind| {
                try code.prefix.append(code.a, kind);
                continue;
            }
            if (code.prefix.items.len != 0) continue;
            if (eq(name, "Create_Model_Records") or eq(name, "Create_Records")) {
                code.total += 1;
            } else if (eq(name, "CreateArraySet") or eq(name, "CreateListSet") or eq(name, "CreateDictionarySet")) {
                try code.collections.append(code.a, .{ .kind = if (eq(name, "CreateArraySet")) .array else if (eq(name, "CreateListSet")) .list else .dictionary });
            } else if (has(name, "Read_a_") or has(name, "Read_l_")) {
                const item = mem.cutScalar(u8, name[7..], '_') orelse return error.UnknownCollection;
                try code.collections.append(code.a, .{ .kind = if (name[5] == 'a') .array else .list, .fmt = try element(item[0]) });
            } else if (eq(name, "Read_String_v_Single_Dictionary") or eq(name, "Read_String_v_String_Dictionary")) {
                try code.collections.append(code.a, .{ .kind = .dictionary, .fmt = if (eq(name, "Read_String_v_Single_Dictionary")) "tf" else "tt" });
            }
        }
    }

    fn callName(code: *const Dispatch, call: Text) ?Text {
        const token = mem.cutScalar(u8, call, ',') orelse return null;
        if (has(token[0], "0x")) {
            const value = std.fmt.parseInt(u64, token[0], 0) catch return null;
            if (value < 0x180000000 or value > 0x27fffffff) return null;
            return code.functions.get(@intCast(value - 0x180000000));
        }
        return if (mem.cutScalarLast(u8, token[0], '.')) |q| q[1] else token[0];
    }

    fn destination(code: *const Dispatch, body: Text, rva: u32, at: usize) ?Text {
        if (at + 5 > body.len or body[at] != 0xe8) return null;
        const rel = mem.readInt(i32, body[at + 1 ..][0..4], .little);
        const address = @as(i64, rva) + @as(i64, @intCast(at)) + 5 + rel;
        return setter(code.functions.get(std.math.cast(u32, address) orelse return null) orelse return null);
    }

    pub fn order(code: *const Dispatch, binary: Text) ![]const Text {
        const load = code.load orelse return error.NoLoaderMethod;
        if (@as(usize, load.offset) + load.len > binary.len) return error.InvalidOffset;
        // The declared length covers the truncated listing, not the tail.
        // Scan for the first pair inside it, then check every continuation.
        const body = binary[load.offset..];
        const ref = code.prefix.items;
        const first = for (0..load.len) |pos| {
            const one = code.destination(body, load.rva, pos) orelse continue;
            if (!eq(one, ref[0])) continue;
            const two = code.destination(body, load.rva, pos + 64) orelse continue;
            if (eq(two, ref[1])) break pos;
        } else return error.NoRecordDispatch;
        const result = try code.a.alloc(Text, code.total);
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        if (ref.len > result.len) return error.InvalidSetterOrder;
        for (result, 0..) |*out, i| {
            const name = code.destination(body, load.rva, first + i * 64) orelse return error.InvalidSetterAddress;
            if (!code.readers.contains(name) or seen.contains(name) or (i < ref.len and !eq(ref[i], name))) return error.InvalidSetterOrder;
            try seen.put(code.a, name, {});
            out.* = name;
        }
        return result;
    }
};

fn setter(name: Text) ?Text {
    if (has(name, "Set_v_") and src.ends(name, "_Fields") and name.len > 13) return name[6 .. name.len - 7];
    return null;
}

fn reader(a: Allocator, name: Text, body: Text) !Body {
    var result = Body{};
    var calls: std.ArrayList(u8) = .empty;
    var lines = mem.splitScalar(u8, body, '\n');
    var slot: ?Text = null;
    while (lines.next()) |line| {
        if (slot) |k| {
            if (mem.indexOf(u8, line, " Call r") != null) {
                const token: u8 = switch (try std.fmt.parseInt(u32, k, 10)) {
                    464 => '?',
                    544 => 'H',
                    560 => 'i',
                    624 => 'f',
                    672 => 's',
                    else => return error.UnknownReaderSlot,
                };
                try calls.append(a, token);
            }
            slot = null;
        }
        if (mem.cut(u8, line, "Move rdx, [rdx+")) |c| {
            if (c[1].len >= 4 and c[1][3] == ']') slot = c[1][0..3];
        }
        if (result.base == null) if (mem.cut(u8, line, "Call GameModelLoader.")) |rest| {
            if (mem.cutScalar(u8, rest[1], ',')) |call| result.base = setter(call[0]);
        };
        if (result.path == null) if (mem.cut(u8, line, "typeof(")) |start| {
            const q = mem.cutScalar(u8, start[1], ')') orelse continue;
            const parts = mem.cutScalarLast(u8, q[0], '.') orelse continue;
            if (has(q[0], "Assets.") and eq(parts[1], name)) result.path = q[0];
        };
    }
    result.reads = calls.items;
    return result;
}

fn element(kind: Text) !Text {
    if (eq(kind, "Int32") or eq(kind, "TowerSet") or eq(kind, "AreaType")) return "i";
    if (eq(kind, "Single")) return "f";
    if (eq(kind, "String")) return "t";
    if (eq(kind, "Bounds")) return "ii";
    if (eq(kind, "TargetType")) return "s?";
    if (eq(kind, "TowerTypeImmunity")) return "si";
    if (eq(kind, "Keyframe")) return "ffffff";
    if (eq(kind, "Vector3")) return "fff";
    if (eq(kind, "PrefabReference") or eq(kind, "SpriteReference") or eq(kind, "AudioClipReference")) return "s";
    return error.UnknownCollection;
}
