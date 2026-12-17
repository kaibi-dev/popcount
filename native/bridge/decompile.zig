//! Either query a versioned cache, prepare its Ghidra inputs, or export.
const std = @import("std");
const tools = @import("common.zig");
const src = @import("../assets/source.zig");
const symbols = @import("symbols.zig");
const meta = @import("metadata.zig");
const Text = tools.Text;
const Context = tools.Context;
const eq = tools.eq;
const Allocator = tools.Allocator;
const Dir = std.Io.Dir;
const Mode = enum { list, show, annotate, prepare, usage, @"export" };
pub const Options = struct {
    input: symbols.Options = .{},
    mode: Mode = .@"export",
    all: bool = false,
    queries: std.ArrayList(Text) = .empty,
    ghidra: ?Text = null,
    java: ?Text = null,
    pub fn parse(c: Context, args: []const Text) !Options {
        var it = tools.Args{ .list = args };
        var v = Options{};
        while (it.next()) |key| {
            if (!src.has(key, "--")) {
                if (key.len == 0) return error.EmptyQuery;
                try v.queries.append(c.a, key);
            } else if (eq(key, "--all")) v.all = true else if (eq(key, "--ghidra")) v.ghidra = try it.value() else if (eq(key, "--java")) v.java = try it.value() else if (!try v.input.parse(&it, key)) {
                if (v.mode != .@"export") return error.ConflictingOptions;
                v.mode = std.meta.stringToEnum(Mode, key[2..]) orelse return error.InvalidArguments;
            }
        }
        if (v.all == (v.queries.items.len != 0)) return error.ExpectedQueriesOrAll;
        if (v.input.output == null) {
            const suffix = if (v.input.namespace == .Simulation) "" else try std.fmt.allocPrint(c.a, "-{s}", .{try std.ascii.allocLowerString(c.a, @tagName(v.input.namespace))});
            v.input.output = try std.fmt.allocPrint(c.a, "runs/ghidra-{s}{s}", .{ src.build, suffix });
        }
        return v;
    }
};
pub const Alias = struct { token: Text, name: Text };
pub const Targets = std.AutoArrayHashMapUnmanaged(u32, std.ArrayList(Alias));

fn matches(queries: []const Text, name: Text, token: Text, rva: u32) !bool {
    if (queries.len == 0) return true;
    for (queries) |q| {
        if (std.ascii.startsWithIgnoreCase(q, "0x")) {
            const n = try symbols.hex(q);
            if (n == rva or n == try symbols.hex(token)) return true;
        } else if (std.ascii.findIgnoreCase(name, q) != null) return true;
    }
    return false;
}
pub fn select(a: Allocator, index: *const symbols.Index, queries: []const Text) !Targets {
    var targets = Targets.empty;
    for (index.methods.map.keys(), index.methods.map.values()) |token, entry| {
        if (entry.rva == null) continue;
        const address = try symbols.hex(entry.rva.?);
        const name = try std.fmt.allocPrint(a, "{s}.{s}", .{ entry.type, entry.method });
        if (!try matches(queries, name, token, address)) continue;
        const item = try targets.getOrPut(a, address);
        if (!item.found_existing) item.value_ptr.* = .empty;
        try item.value_ptr.append(a, .{ .token = token, .name = name });
    }
    if (targets.count() == 0) return error.NoConcreteMethods;
    return targets;
}
fn display(c: Context, dir: Dir, v: Options, index: *const symbols.Index) !void {
    const targets = try select(c.a, index, v.queries.items);
    var seen: std.AutoHashMapUnmanaged(u32, void) = .empty;
    const scan = v.mode == .list and targets.count() > 64;
    if (scan and try c.exists(dir, "c")) {
        const folder = try dir.openDir(c.io, "c", .{ .iterate = true });
        defer folder.close(c.io);
        var it = folder.iterate();
        while (try it.next(c.io)) |entry| {
            if (entry.kind != .file or entry.name.len != 10 or !src.ends(entry.name, ".c")) continue;
            const addr = std.fmt.parseInt(u32, entry.name[0..8], 16) catch continue;
            try seen.put(c.a, addr, {});
        }
    }
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch.deinit();
    for (targets.keys(), targets.values()) |rva, aliases| {
        _ = scratch.reset(.retain_capacity);
        const a = scratch.allocator();
        const file = try symbols.fileName(a, rva);
        if (v.mode == .show) {
            const bytes = try src.text(dir, c.io, a, file);
            try c.w.writeAll(bytes);
            if (!src.ends(bytes, "\n")) try c.w.writeByte('\n');
        } else {
            const exists = if (scan) seen.contains(rva) else try c.exists(dir, file);
            const path = if (exists) try std.fs.path.join(a, &.{ v.input.output.?, file }) else "(unexported)";
            for (aliases.items) |alias| try c.w.print("{s} 0x{X:0>8} {s} {s}\n", .{ alias.token, rva, alias.name, path });
        }
    }
}
pub fn run(c: Context, args: []const Text) !void {
    const v = try Options.parse(c, args);
    const dest = v.input.output.?;
    const ns = v.input.namespace;
    if (v.mode == .usage and !v.all) return error.ExpectedAll;
    const should_open = v.mode == .show or v.mode == .list or v.mode == .annotate;
    const dir = if (v.mode == .usage) tools.cwd() else if (should_open) try tools.cwd().openDir(c.io, dest, .{}) else try tools.cwd().createDirPathOpen(c.io, dest, .{});
    defer if (v.mode != .usage) dir.close(c.io);
    const cache = if (v.mode != .usage and (should_open or try c.exists(dir, "index.json"))) try symbols.Index.load(c, dir, ns) else null;
    if (v.mode == .show or v.mode == .list) return display(c, dir, v, &cache.?);
    const dump = try tools.cwd().openDir(c.io, v.input.dump, .{});
    defer dump.close(c.io);
    const blob = try meta.Blob.load(c, dump);
    const game = v.input.game orelse try (try c.json(dump, "dump-info.json", 1024 * 1024)).str("install_dir");
    const image = try meta.Image.load(c, game);
    if (v.mode == .prepare) {
        const p = try @import("prepare.zig").prepare(c, v, dir, dump, &blob, &image);
        return c.line(.{ .namespace = ns, .selected = p.targets.count(), .summary = p.summary });
    }
    var usage = try @import("operands.zig").Usage.init(c.a, &image, &blob);
    if (v.mode == .usage) return c.line(.{ .build = src.build, .types = blob.tables[19].count, .slots = usage.labels.len, .references = try usage.inventory() });
    if (v.mode == .annotate) {
        const selected = try select(c.a, &cache.?, v.queries.items);
        var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer scratch.deinit();
        var temp = c;
        temp.a = scratch.allocator();
        for (selected.keys()) |addr| {
            _ = scratch.reset(.retain_capacity);
            try usage.update(temp, dir, addr);
        }
        return c.line(.{ .namespace = ns, .bodies = selected.count(), .references = usage.counts });
    }
    const prepared = try @import("prepare.zig").prepare(c, v, dir, dump, &blob, &image);
    try @import("ghidra.zig").execute(c, v, dir, game, &prepared, &usage);
}
