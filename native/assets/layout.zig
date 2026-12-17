//! Reconstruct GameModelLoader's column passes from declarations, matching
//! each pass against the BinaryReader calls in the supplied engine listing.
const std = @import("std");
const Io = std.Io;
const mem = std.mem;
const src = @import("source.zig");
const Text = src.Text;
const Allocator = mem.Allocator;
const eq = src.eq;
const trim = src.trim;
const code = @import("dispatch.zig");

pub const Field = struct { name: Text, fmt: Text, declared: Text };
pub const Record = struct { name: Text, passes: []const []const Field };

pub const Layout = struct {
    build: Text = src.build,
    prefix: usize,
    collections: []const code.Collection,
    records: []const Record,

    pub fn recover(a: Allocator, io: Io, dump: Io.Dir, game: Io.Dir) !Layout {
        try src.checkDump(dump, io, a);
        const files = try dump.openDir(io, "src/Assembly-CSharp", .{});
        defer files.close(io);
        const program = try code.Dispatch.recover(a, files, dump, io);
        const ordered = blk: {
            const heap = std.heap.page_allocator;
            const assembly = try game.readFileAlloc(io, "GameAssembly.dll", heap, .limited(128 * 1024 * 1024));
            defer heap.free(assembly);
            try src.verify(assembly, src.assembly_hash);
            break :blk try program.order(assembly);
        };
        const records = try a.alloc(Record, ordered.len);
        var context = Context{ .a = a, .io = io, .files = files, .program = &program };
        for (ordered, records) |name, *r| {
            r.* = .{ .name = name, .passes = context.passes(name, 0) catch |err| {
                std.debug.print("GameModelLoader.Set_v_{s}_Fields: {s}\n", .{ name, @errorName(err) });
                return err;
            } };
        }
        return .{ .collections = program.collections.items, .records = records, .prefix = program.prefix.items.len };
    }
};

fn format(declared: Text) Text {
    const name = if (mem.cutScalarLast(u8, declared, '.')) |pair| pair[1] else declared;
    const keys = [_]Text{ "float", "bool", "string", "DisplayCategory", "PrefabReference", "SpriteReference", "AudioClipReference", "TargetType", "Vector2", "Vector3" };
    for (keys, [_]Text{ "f", "?", "t", "H", "s", "s", "s", "s?", "ff", "fff" }) |key, fmt| if (eq(name, key)) return fmt;
    return "i";
}

fn fileName(a: Allocator, name: Text, reader: code.Body) !?Text {
    const raw = if (src.has(name, "Assets_Scripts_")) try mem.replaceOwned(u8, a, name, "_", "/") else if (eq(name, "CollisionGroupData")) "Assets/Scripts/Models/Physics/CollisionGroupModel" else if (eq(name, "FilterInvisibleSubIntelModel")) "Assets/Scripts/Models/Towers/Filters/FilterInvisibleSubIntelModel" else if (reader.path) |path| try mem.replaceOwned(u8, a, path, ".", "/") else return null;
    for (raw) |c| if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '/') return error.InvalidDeclarationPath;
    if (!src.has(raw, "Assets/")) return error.InvalidDeclarationPath;
    return try std.fmt.allocPrint(a, "{s}.cs", .{raw});
}

const Decl = struct { fields: []const Field = &.{}, base: ?Text = null };

fn field(declaration: Text) !Field {
    var line = declaration;
    var consumed = false;
    while (mem.cutScalar(u8, line, ' ')) |pair| {
        const q = pair[0];
        if (!(eq(q, "public") or eq(q, "private") or eq(q, "protected") or eq(q, "internal") or eq(q, "readonly"))) break;
        line = pair[1];
        consumed = true;
    }
    if (!consumed or !src.ends(line, ";")) return error.InvalidDeclaration;
    const parts = mem.cutScalarLast(u8, line[0 .. line.len - 1], ' ') orelse return error.InvalidDeclaration;
    return .{ .name = parts[1], .fmt = format(parts[0]), .declared = parts[0] };
}

fn parse(a: Allocator, data: Text, nested: bool) !Decl {
    var rows = mem.splitScalar(u8, data, '\n');
    var fields: std.ArrayList(Field) = .empty;
    var parent: ?Text = null;
    var skip = false;
    var include = false;
    while (rows.next()) |raw| {
        const line = if (nested) blk: {
            if (!src.has(raw, "\t\t")) continue;
            break :blk raw[1..];
        } else raw;
        if (src.has(line, "public ") and mem.indexOf(u8, line, "class ") != null) {
            if (mem.cut(u8, line, ": ")) |pair| parent = trim(pair[1]);
        }
        const item = trim(line);
        if (src.has(line, "\t[FieldOffset(")) {
            const declaration = trim(rows.next() orelse return error.MissingDeclaration);
            if (!skip and (include or src.has(declaration, "public "))) try fields.append(a, try field(declaration));
        } else if (src.has(item, "[")) {
            skip = skip or eq(item, "[NonSerialized]");
            include = include or eq(item, "[DataMember]") or eq(item, "[SerializeField]");
            continue;
        }
        skip = false;
        include = false;
    }
    return .{ .fields = fields.items, .base = parent };
}

fn reads(a: Allocator, fields: []const Field) !Text {
    var out: std.ArrayList(u8) = .empty;
    for (fields) |f| try out.appendSlice(a, if (eq(f.fmt, "t")) "?s" else f.fmt);
    return out.items;
}

const Passes = []const []const Field;
const Context = struct {
    a: Allocator,
    io: Io,
    files: Io.Dir,
    program: *const code.Dispatch,
    cache: std.StringHashMapUnmanaged(Passes) = .empty,

    fn passes(ctx: *Context, name: Text, depth: u8) anyerror!Passes {
        if (ctx.cache.get(name)) |known| return known;
        if (depth >= 32) return error.InvalidBaseType;
        const reader = ctx.program.readers.get(name) orelse return error.MissingSetter;
        const decl = if (try fileName(ctx.a, name, reader)) |path| try parse(ctx.a, try src.text(ctx.files, ctx.io, ctx.a, path), eq(name, "CollisionGroupData")) else Decl{};
        const current = try reads(ctx.a, decl.fields);
        var prior: Passes = &.{};
        if (!eq(current, reader.reads)) {
            // A short inherited loop can be inlined before the derived loop.
            const base = decl.base orelse return error.UnmatchedFieldReads;
            if (eq(base, name) or !ctx.program.readers.contains(base)) return error.UnmatchedFieldReads;
            prior = try ctx.passes(base, depth + 1);
            if (prior.len == 0) return error.MissingParentPass;
            const top = try reads(ctx.a, prior[prior.len - 1]);
            if (reader.reads.len != top.len + current.len or !src.has(reader.reads, top) or !src.ends(reader.reads, current)) return error.InlinedFieldMismatch;
        } else if (reader.base) |base| prior = try ctx.passes(base, depth + 1);
        const inherited = try ctx.a.alloc([]const Field, prior.len + @as(usize, @intFromBool(decl.fields.len != 0)));
        @memcpy(inherited[0..prior.len], prior);
        if (decl.fields.len != 0) inherited[prior.len] = decl.fields;
        try ctx.cache.put(ctx.a, name, inherited);
        return inherited;
    }
};
