//! Generate Ghidra's method table, type table and checked token index.
const std = @import("std");
const common = @import("common.zig");
const src = @import("../assets/source.zig");
const symbols = @import("symbols.zig");
const meta = @import("metadata.zig");
const signatures = @import("signatures.zig");
const Layout = @import("layouts.zig").Layout;
const query = @import("decompile.zig");
const Text = common.Text;
const Allocator = common.Allocator;
const Writer = std.Io.Writer;

// Native helpers without managed declarations. Valid only for the pinned PE.
const helpers = [_]struct { u32, Text }{
    .{ 0x42b2a0, "il2cpp_codegen_initialize_runtime_metadata\t-\tvoid\tvoid*\tmetadata" },
    .{ 0x42a5d0, "gc_write_barrier\t-\tvoid\tvoid*\tfield\tvoid*\tvalue" },
    .{ 0x42b580, "il2cpp_runtime_class_init\t-\tvoid\tvoid*\tklass" },
    .{ 0x42b4b0, "noreturn_raise_exception\t-\tvoid\tvoid*\texception\tvoid*\tmethod" },
    .{ 0x42b4f0, "noreturn_42b4f0\t-\tvoid" },
    .{ 0x4c5020, "ceil\t-\tf64\tf64\tx" },
    .{ 0x4c5220, "ceilf\t-\tf32\tf32\tx" },
    .{ 0x4c50f0, "floorf\t-\tf32\tf32\tx" },
    .{ 0x4c4b30, "modf\t-\tf64\tf64\tx\tf64*\tintegral" },
};
fn row(a: Allocator, w: *Writer, layout: *Layout, image: *const meta.Image, aliases: []const signatures.Alias, targets: ?[]const query.Alias) !void {
    const chosen = for (aliases) |alias| {
        if (alias.selected) break alias;
    } else aliases[0];
    const m = chosen.method;
    const size = if (image.end(m.rva)) |limit| limit - m.rva else m.size;
    if (m.types.len != m.parameters.len) return error.ParameterCount;
    try w.print("{d}\t{d}\t{s}{s}__{s}\t", .{ m.rva, size, if (aliases.len > 1) @as(Text, "shared_") else @as(Text, ""), try signatures.short(a, chosen.owner), try signatures.identifier(a, m.name) });
    if (targets) |labels| {
        for (labels, 0..) |label, i| {
            if (i != 0) try w.writeAll(" | ");
            try w.print("{s} {s}", .{ label.token, label.name });
        }
    } else try w.writeByte('-');
    if (aliases.len == 1) {
        try w.print("\t{s}", .{try layout.resolve(m.result)});
        if (m.instance) try w.print("\t{s}*\tself", .{std.mem.trimEnd(u8, try layout.resolve(chosen.owner), "*")});
        for (m.types, m.parameters, 0..) |ty, parameter, i| {
            const name = if (parameter != null and parameter.?.len != 0) try signatures.identifier(a, parameter.?) else try std.fmt.allocPrint(a, "arg{d}", .{i});
            try w.print("\t{s}\t{s}", .{ try layout.resolve(ty), name });
        }
    }
    try w.writeByte('\n');
}

fn methodTable(a: Allocator, image: *const meta.Image, layout: *Layout, groups: *const signatures.Aliases, csv: symbols.Csv, targets: *const query.Targets, all: *const query.Targets) !Text {
    var output: Writer.Allocating = .init(a);
    const w = &output.writer;
    const keys = try a.alloc(u32, groups.count());
    var k = groups.keyIterator();
    for (keys) |*key| key.* = k.next().?.*;
    std.mem.sortUnstable(u32, keys, {}, std.sort.asc(u32));
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch.deinit();
    const temp = scratch.allocator();
    for (keys) |rva| {
        _ = scratch.reset(.retain_capacity);
        try row(temp, w, layout, image, groups.get(rva).?.items, if (targets.contains(rva)) all.get(rva).?.items else null);
    }
    var extra: std.AutoHashMapUnmanaged(u64, void) = .empty;
    var it = csv;
    while (try it.next()) |r| {
        // The CSV also contains 64-bit zero-width external placeholders.
        // Preserve their names without selecting them for disassembly.
        const rva = try std.fmt.parseInt(u64, r.rva, 0);
        if ((rva <= 0xffffffff and groups.contains(@intCast(rva))) or extra.contains(rva)) continue;
        _ = scratch.reset(.retain_capacity);
        try extra.put(a, rva, {});
        const head = src.trim(if (std.mem.cutScalar(u8, r.member, '(')) |pair| pair[0] else r.member);
        const name = if (std.mem.cutScalarLast(u8, head, ' ')) |pair| pair[1] else head;
        const both = try std.fmt.allocPrint(temp, "{s}__{s}", .{ r.owner, name });
        try w.print("{d}\t{d}\t{s}\t-\n", .{ rva, try symbols.hex(r.size), try signatures.identifier(temp, both) });
    }
    for (helpers) |helper| try w.print("{d}\t1\t{s}\n", helper);
    return output.written();
}

pub const Prepared = struct { summary: symbols.Summary, targets: query.Targets };
pub fn prepare(c: common.Context, v: query.Options, dir: std.Io.Dir, dump: std.Io.Dir, blob: *const meta.Blob, image: *const meta.Image) !Prepared {
    const a = c.a;
    const ns = v.input.namespace;
    const types = try symbols.allTypes(a, blob);
    const csv = try symbols.Csv.init(c, dump);
    var index = try symbols.audit(c, ns, dump, blob, &types, csv, image);
    const stubs = try signatures.load(c, dump, dir, v.input, image);
    const aliases = try signatures.indexRanges(a, &index, &stubs, image);
    const targets = try query.select(a, &index, v.queries.items);
    const all = if (v.all) targets else try query.select(a, &index, &.{});
    var layout = Layout{ .a = a, .types = &stubs, .slots = &types, .blob = blob };
    const fields = try layout.fields(ns);
    const methods = try methodTable(a, image, &layout, &aliases, csv, &targets, &all);
    const json = try std.json.Stringify.valueAlloc(a, index, .{ .emit_null_optional_fields = false });
    try c.replace(dir, "fields.tsv", fields);
    try c.replace(dir, "methods.tsv", methods);
    try c.replace(dir, "index.json", json);
    return .{ .summary = index.summary, .targets = targets };
}
