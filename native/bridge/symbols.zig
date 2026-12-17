//! Join each Cpp2IL listing to v39 metadata by declaring type and ordinal.
//! The CSV lacks some compiler-generated addresses, never infer them by name.
const std = @import("std");
const src = @import("../assets/source.zig");
const tools = @import("common.zig");
const meta = @import("metadata.zig");
const get = meta.get;
const Text = tools.Text;
const Context = tools.Context;
const Allocator = tools.Allocator;
const eq = tools.eq;
const mem = std.mem;
pub const Namespace = enum { Simulation, Models, SimulationTests, Data };
pub const Kind = enum { method, abstract, runtime };
pub const Range = struct { rva: u32, offset: u32, size: u32 };
pub const Method = struct {
    type: Text,
    method: Text,
    listing: Text,
    ordinal: u32,
    kind: Kind,
    instructions: u32,
    unresolved: u32,
    slot: ?u16 = null,
    rva: ?Text = null,
    offset: ?u32 = null,
    size: ?u32 = null,
    pseudocode: ?Text = null,

    pub fn range(self: Method) !?Range {
        return .{ .rva = try hex(self.rva orelse return null), .offset = self.offset orelse return error.MissingOffset, .size = self.size orelse return error.MissingSize };
    }
};
pub const Summary = struct {
    types: u32 = 0,
    indexed: u32 = 0,
    methods: u32 = 0,
    disassembled: u32 = 0,
    abstract: u32 = 0,
    partialISIL: u32 = 0,
    returnOnly: u32 = 0,
    withoutAddress: ?u32 = null,
    recoveredAddresses: ?u32 = null,
    distinctBodies: ?u32 = null,
};
pub const Index = struct {
    build: Text = src.build,
    namespace: Namespace = .Simulation,
    binaryChecked: bool = false,
    summary: Summary = .{},
    methods: std.json.ArrayHashMap(Method) = .{},
    pub fn load(c: Context, dir: std.Io.Dir, ns: Namespace) !Index {
        const text = try c.read(dir, "index.json", 64 * 1024 * 1024);
        const data = try std.json.parseFromSliceLeaky(Index, c.a, text, .{ .ignore_unknown_fields = true });
        if (!eq(data.build, src.build) or ns != data.namespace or data.methods.map.count() != data.summary.methods) return error.UnrelatedIndex;
        return data;
    }
};

pub fn hex(key: Text) !u32 {
    if (key.len < 3 or key[0] != '0' or std.ascii.toLower(key[1]) != 'x') return error.InvalidHex;
    return std.fmt.parseInt(u32, key[2..], 16);
}
pub fn tokenText(a: Allocator, token: u32) !Text {
    return std.fmt.allocPrint(a, "0x{x}", .{token});
}
pub fn fileName(a: Allocator, rva: u32) !Text {
    return std.fmt.allocPrint(a, "c/{x:0>8}.c", .{rva});
}

pub const Csv = struct {
    rows: mem.SplitIterator(u8, .scalar),
    pub fn init(c: Context, dump: std.Io.Dir) !Csv {
        const data = try c.read(dump, "native/methods.csv", 128 * 1024 * 1024);
        var lines = mem.splitScalar(u8, data, '\n');
        if (!eq(src.trim(lines.next() orelse return error.MissingHeader), "rva,file_offset,length,token,assembly,type,member,file,line")) return error.UnrecognizedHeader;
        return .{ .rows = lines };
    }
    pub const Row = struct { rva: Text, offset: Text, size: Text, token: Text, owner: Text, member: Text, path: Text };
    fn field(rest: *Text) !Text {
        if (rest.len > 0 and rest.*[0] == '"') {
            var i: usize = 1;
            while (i < rest.len) : (i += 1) {
                if (rest.*[i] != '"') continue;
                if (i + 1 < rest.len and rest.*[i + 1] == '"') {
                    i += 1;
                    continue;
                }
                if (i + 1 == rest.len or rest.*[i + 1] != ',') return error.InvalidCsv;
                const value = rest.*[1..i];
                rest.* = rest.*[i + 2 ..];
                return value;
            }
            return error.InvalidCsv;
        }
        const p = mem.cutScalar(u8, rest.*, ',') orelse return error.InvalidCsv;
        rest.* = p[1];
        return p[0];
    }
    pub fn next(csv: *Csv) !?Row {
        while (csv.rows.next()) |line| {
            var rest = src.trim(line);
            if (rest.len == 0) continue;
            const rva = try field(&rest);
            const offset = try field(&rest);
            const size = try field(&rest);
            const token = try field(&rest);
            _ = try field(&rest);
            const owner = try field(&rest);
            const member = try field(&rest);
            const path = try field(&rest);
            return .{ .rva = rva, .offset = offset, .size = size, .token = token, .owner = owner, .member = member, .path = path };
        }
        return null;
    }
};

pub const Type = struct {
    first: u32,
    count: u16,
    pub fn methods(blob: *const meta.Blob, index: u32) !Type {
        const row = try blob.tables[19].row(index);
        return .{ .first = get(u32, row, 30), .count = get(u16, row, 58) };
    }
    pub fn method(t: Type, blob: *const meta.Blob, index: u32) !struct { name: Text, token: u32, kind: Kind, slot: ?u16 } {
        if (index >= t.count) return error.UnexpectedOrdinal;
        const d = try blob.tables[5].row(t.first + index);
        const kind: Kind = if (get(u16, d, 24) & 1024 != 0) .abstract else if (get(u16, d, 26) & 3 == 3) .runtime else .method;
        const slot = get(u16, d, 28);
        return .{ .name = blob.string(get(u32, d, 0)), .token = get(u32, d, 20), .kind = kind, .slot = if (slot == 0xffff) null else slot };
    }
};
pub const Types = std.StringHashMapUnmanaged(Type);
pub fn allTypes(a: Allocator, blob: *const meta.Blob) !Types {
    var types = Types.empty;
    for (blob.first..blob.end) |i| {
        const t = try Type.methods(blob, @intCast(i));
        if (t.count == 0) continue;
        const name = try blob.typeName(a, @intCast(i), true);
        if (types.contains(name)) return error.DuplicateType;
        try types.put(a, name, t);
    }
    return types;
}

fn listingPaths(a: Allocator, io: std.Io, dir: std.Io.Dir) ![]const Text {
    var paths: std.ArrayList(Text) = .empty;
    var walker = try dir.walk(a);
    defer walker.deinit();
    while (try walker.next(io)) |entry| {
        if (entry.kind != .file or !src.ends(entry.path, ".txt")) continue;
        const path = try a.dupe(u8, entry.path);
        mem.replaceScalar(u8, path, '\\', '/');
        try paths.append(a, path);
    }
    mem.sortUnstable(Text, paths.items, {}, struct {
        fn less(_: void, left: Text, right: Text) bool {
            return std.ascii.orderIgnoreCase(left, right) == .lt;
        }
    }.less);
    return paths.items;
}

pub fn audit(c: Context, ns: Namespace, dump: std.Io.Dir, blob: *const meta.Blob, types: *const Types, csv: Csv, image: ?*const meta.Image) !Index {
    const a = c.a;
    const prefix = try std.fmt.allocPrint(a, "Assets.Scripts.{s}.", .{@tagName(ns)});
    const root = try std.fmt.allocPrint(a, "Assembly-CSharp/Assets/Scripts/{s}/", .{@tagName(ns)});
    const base = try dump.openDir(c.io, try std.fs.path.join(a, &.{ "raw/cpp2il_isil/IsilDump", root }), .{ .iterate = true });
    defer base.close(c.io);
    var result = Index{ .namespace = ns, .binaryChecked = image != null };
    const stats = &result.summary;
    var it = types.keyIterator();
    while (it.next()) |name| if (src.has(name.*, prefix)) {
        stats.types += 1;
    };
    var addresses: std.AutoHashMapUnmanaged(u32, Csv.Row) = .empty;
    var entries = csv;
    while (try entries.next()) |r| {
        if (!src.has(r.path, root)) continue;
        const key = try hex(r.token);
        if (addresses.contains(key)) return error.DuplicateToken;
        try addresses.put(a, key, r);
    }
    stats.indexed = addresses.count();
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch.deinit();
    for (try listingPaths(a, c.io, base)) |path| {
        errdefer std.log.err("Listing {s}", .{path});
        _ = scratch.reset(.retain_capacity);
        const data = src.bom(try base.readFileAlloc(c.io, path, scratch.allocator(), .limited(64 * 1024 * 1024)));
        var methods = mem.splitSequence(u8, data, "\nMethod: ");
        const header = src.trim(methods.next() orelse return error.NoHeader);
        if (!src.has(header, "Type: ")) return error.InvalidListing;
        const found = types.getEntry(header[6..]) orelse return error.UnknownOwner;
        const owner = found.key_ptr.*;
        if (!src.has(owner, prefix) or seen.contains(owner)) return error.UnexpectedOwner;
        try seen.put(a, owner, {});
        const t = found.value_ptr.*;
        var ordinal: u32 = 0;
        while (methods.next()) |body| {
            const def = try t.method(blob, ordinal);
            errdefer std.log.err("Ordinal {d}, {s}, token 0x{x}", .{ ordinal, def.name, def.token });
            const sig = mem.cutScalar(u8, body, '\n') orelse return error.MissingSignature;
            const pieces = mem.cut(u8, sig[1], "ISIL:") orelse return error.MissingIsil;
            const asm_text = if (mem.cut(u8, pieces[0], "Disassembly:")) |code| src.trim(code[1]) else "";
            if ((def.kind != .abstract and asm_text.len == 0) or mem.find(u8, sig[0], try std.fmt.allocPrint(scratch.allocator(), "{s}(", .{def.name})) == null) return error.MismatchedMethod;
            var m = Method{
                .type = owner,
                .method = def.name,
                .ordinal = ordinal,
                .listing = path,
                .kind = def.kind,
                .slot = def.slot,
                .instructions = if (asm_text.len == 0) 0 else @intCast(mem.countScalar(u8, asm_text, '\n') + 1),
                .unresolved = @intCast(mem.count(u8, pieces[1], "NotImplemented ")),
            };
            if (addresses.fetchRemove(def.token)) |address| {
                const r = address.value;
                m.rva = r.rva;
                m.offset = try hex(r.offset);
                m.size = try hex(r.size);
                if (image) |p| if (m.size.? == 0 or @as(usize, m.offset.?) + m.size.? > p.bytes.len) return error.InvalidMethodRange;
            } else if (asm_text.len != 0) stats.withoutAddress = (stats.withoutAddress orelse 0) + 1;
            stats.methods += 1;
            stats.disassembled += @intFromBool(m.instructions > 0);
            stats.abstract += @intFromBool(def.kind == .abstract);
            stats.partialISIL += @intFromBool(m.unresolved > 0);
            stats.returnOnly += @intFromBool(eq(asm_text, "ret 0"));
            try result.methods.map.put(a, try tokenText(a, def.token), m);
            ordinal += 1;
        }
        if (ordinal != t.count) return error.MissingMethods;
    }
    if (seen.count() != stats.types or addresses.count() != 0 or result.methods.map.count() != stats.methods) return error.UnmatchedDefinitions;
    return result;
}

pub const Options = struct {
    namespace: Namespace = .Simulation,
    dump: Text = "btd6_engine_dump",
    game: ?Text = null,
    output: ?Text = null,
    pub fn parse(v: *Options, it: *tools.Args, key: Text) !bool {
        if (eq(key, "--namespace")) v.namespace = std.meta.stringToEnum(Namespace, try it.value()) orelse return error.InvalidNamespace else if (eq(key, "--dump")) v.dump = try it.value() else if (eq(key, "--game")) v.game = try it.value() else if (eq(key, "--out")) v.output = try it.value() else return false;
        return true;
    }
};
pub fn run(c: Context, args: []const Text) !void {
    var v = Options{};
    var it = tools.Args{ .list = args };
    while (it.next()) |key| if (!try v.parse(&it, key)) return error.InvalidArguments;
    if (v.output) |path| try c.checkNew(path);
    const dump = try tools.cwd().openDir(c.io, v.dump, .{});
    defer dump.close(c.io);
    const blob = try meta.Blob.load(c, dump);
    const types = try allTypes(c.a, &blob);
    const image = if (v.game) |path| try meta.Image.load(c, path) else null;
    const csv = try Csv.init(c, dump);
    const result = try audit(c, v.namespace, dump, &blob, &types, csv, if (image) |*p| p else null);
    if (v.output) |path| {
        const bytes = try std.json.Stringify.valueAlloc(c.a, result, .{ .emit_null_optional_fields = false });
        try @import("../assets.zig").save(c.io, path, bytes);
    }
    try c.line(result.summary);
}
