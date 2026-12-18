//! Source-level inspection is optional. A cached, build-pinned layout is
//! enough to read a local model without a second pass over C# declarations.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const src = @import("assets/source.zig");
const Text = src.Text;
const reader = @import("assets/reader.zig");
const graph = @import("assets/graph.zig");
const line = @import("core/jsonl.zig").line;
pub const data = @import("assets/data.zig");
pub const Layout = reader.Layout;
pub const Graph = graph.Graph;

const layout_hash = "287eda85660f902b32f6481dc1d86c8032f7db4d4a45780133209fb96ce67de8";

pub fn save(io: Io, path: Text, bytes: Text) !void {
    const cwd = Io.Dir.cwd();
    const dest = try cwd.createFile(io, path, .{ .exclusive = true });
    errdefer cwd.deleteFile(io, path) catch {};
    defer dest.close(io);
    try dest.writeStreamingAll(io, bytes);
}

pub fn schema(a: Allocator, io: Io, dump_path: Text, game_path: Text, path: Text, w: *Io.Writer) !void {
    const dump = try Io.Dir.cwd().openDir(io, dump_path, .{});
    defer dump.close(io);
    const game = try Io.Dir.cwd().openDir(io, game_path, .{});
    defer game.close(io);
    const layout = try Layout.recover(a, io, dump, game);
    const bytes = try std.json.Stringify.valueAlloc(a, layout, .{});
    try src.verify(bytes, layout_hash);
    try save(io, path, bytes);
    try line(w, .{ .file = path, .build = src.build, .collections = layout.collections.len, .records = layout.records.len, .prefix = layout.prefix, .sha256 = layout_hash });
}

pub fn models(a: Allocator, io: Io, path: Text, game: Io.Dir) !Graph {
    const bytes = try Io.Dir.cwd().readFileAlloc(io, path, a, .limited(1024 * 1024));
    try src.verify(bytes, layout_hash);
    const layout = try std.json.parseFromSliceLeaky(Layout, a, bytes, .{});
    return reader.load(a, io, game, layout);
}

fn select(g: *const Graph, path: Text) !graph.Record {
    var it = std.mem.splitScalar(u8, path, '/');
    const prefix = it.next() orelse return error.InvalidSelector;
    var current = if (src.eq(prefix, "root")) g.root() else if (std.fmt.parseInt(u32, prefix, 10)) |id|
        try g.record(id)
    else |_|
        try g.named(prefix, it.next() orelse return error.MissingModelName);
    while (it.next()) |field| {
        const slot = try g.slot(try current.value(field).index());
        if (slot.kind == .record) {
            current = (try current.child(field)).?;
            continue;
        }
        var children = try current.children(field);
        const key = it.next() orelse return error.MissingSelector;
        if (std.fmt.parseInt(usize, key, 10)) |i| {
            if (i >= children.items.len) return error.UnknownChild;
            current = try g.record(try children.items[i].index());
        } else |_| {
            while (try children.next()) |item| {
                if (item.is(key) or src.eq(item.name(), key)) {
                    current = item;
                    break;
                }
            } else return error.UnknownChild;
        }
    }
    return current;
}

fn show(g: *const Graph, id: u32, w: *Io.Writer) !void {
    const slot = try g.slot(id);
    if (slot.kind == .record) return line(w, try g.record(id));
    return line(w, .{ .index = id, .kind = slot.kind, .references = slot.refs, .values = slot.values });
}

/// Resolve all requested models against one loaded bundle. --tree emits
/// each referenced slot at most once, including cyclic child graphs.
pub fn inspect(a: Allocator, io: Io, path: Text, game_path: Text, paths: []const Text, w: *Io.Writer) !void {
    const game = try Io.Dir.cwd().openDir(io, game_path, .{});
    defer game.close(io);
    const g = try models(a, io, path, game);
    if (paths.len == 0) return line(w, try g.report());
    const tree = src.eq(paths[0], "--tree");
    const queries = paths[@intFromBool(tree)..];
    if (queries.len == 0) return error.MissingSelector;
    var pending: std.ArrayList(u32) = .empty;
    for (queries) |key| {
        const id = std.fmt.parseInt(u32, key, 10) catch (try select(&g, key)).id;
        _ = try g.slot(id);
        try pending.append(a, id);
    }
    if (!tree) {
        for (pending.items) |id| try show(&g, id, w);
        return;
    }
    const seen = try a.alloc(bool, g.nodes.len);
    @memset(seen, false);
    var i: usize = 0;
    while (i < pending.items.len) : (i += 1) {
        const id = pending.items[i];
        if (id == 0) continue;
        const slot = try g.slot(id);
        if (seen[id]) continue;
        seen[id] = true;
        try show(&g, id, w);
        if (slot.kind == .record) {
            for (slot.values, slot.class.?.links) |v, link| if (link) {
                try pending.append(a, try v.index());
            };
        } else if (slot.refs) {
            for (slot.values) |v| {
                const ref = if (slot.kind == .dictionary) (try v.pair())[1] else v;
                try pending.append(a, try ref.index());
            }
        }
    }
}
pub const scene = @import("assets/scene.zig");
pub const output = @import("assets/output.zig");
pub const rules = @import("assets/rules.zig");
pub const bloons = @import("assets/bloons.zig");
pub const preset = @import("assets/preset.zig");
pub const resolve = @import("assets/resolve.zig");
pub const Compiler = @import("assets/compiler.zig").Compiler;

pub fn scenes(a: Allocator, io: Io, game_path: Text, filter: ?Text, w: *Io.Writer) !void {
    const game = try Io.Dir.cwd().openDir(io, game_path, .{});
    defer game.close(io);
    const g = try data.Game.load(a, io, game);
    if (filter) |name| _ = try g.map(name);
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch.deinit();
    const tmp = scratch.allocator();
    for (g.maps) |entry| {
        if (filter) |name| if (!src.eq(name, entry.name)) continue;
        defer _ = scratch.reset(.retain_capacity);
        const raw = try data.Scene.load(tmp, io, game, &g, entry.name);
        const m = try scene.Map.load(tmp, &raw, entry.name, false);
        var counts = output.object();
        for (m.rows.items) |key| {
            const kind = raw.kind(key);
            try output.put(tmp, &counts, kind, try counts.value(u32, kind, 0) + 1);
        }
        std.mem.sortUnstable(Text, m.issues.items, {}, @import("ingest/digest.zig").less);
        try line(w, .{
            .map = entry.name,
            .difficulty = entry.difficulty,
            .hasWater = entry.water,
            .hash = raw.sha256[0..],
            .areas = (try m.areas.list()).len,
            .paths = m.lanes.items.len,
            .components = counts.v,
            .unsupported = m.issues.items,
        });
    }
}

fn saveJson(a: Allocator, io: Io, dir: Io.Dir, path: Text, n: output.Node) !void {
    const f = try dir.createFile(io, path, .{ .exclusive = true });
    errdefer dir.deleteFile(io, path) catch {};
    defer f.close(io);
    var buf: [65536]u8 = undefined;
    var writer: Io.File.Writer = .init(f, io, &buf);
    try @import("ingest/digest.zig").exportJson(a, &writer.interface, n);
    try writer.interface.flush();
}

pub fn assemble(a: Allocator, io: Io, args: []const [:0]const u8, w: *Io.Writer) !void {
    if (args.len < 4) return error.InvalidArguments;
    const start = Io.Clock.awake.now(io);
    const dest = args[3];
    var options = preset.Options{ .map = args[2] };
    var knowledge: std.ArrayList(Text) = .empty;
    const inventory = @import("catalog/types/power_inventory.zig");
    var powers: std.ArrayList(inventory.Grant) = .empty;
    var export_path: ?Text = null;
    var flags: std.StringHashMapUnmanaged(void) = .empty;
    var i: usize = 4;
    while (i < args.len) {
        const flag = args[i];
        i += 1;
        if (src.eq(flag, "--elite")) {
            if (options.elite) return error.RepeatedOption;
            options.elite = true;
            continue;
        }
        if (i >= args.len) return error.InvalidArguments;
        const v = args[i];
        i += 1;
        if (src.eq(flag, "--power")) {
            if (i >= args.len) return error.InvalidArguments;
            try powers.append(a, .{ .kind = std.meta.stringToEnum(inventory.Kind, v) orelse return error.UnknownPower, .count = try std.fmt.parseInt(u32, args[i], 10) });
            i += 1;
            continue;
        }
        if (src.eq(flag, "--knowledge")) {
            try knowledge.append(a, v);
            continue;
        }
        if ((try flags.getOrPut(a, flag)).found_existing) return error.RepeatedOption;
        if (src.eq(flag, "--boss")) {
            options.boss = try @import("catalog/types/calendar.zig").resolve(v);
            continue;
        }
        if (src.eq(flag, "--grid")) {
            options.grid = std.meta.stringToEnum(@import("catalog/types/grid.zig").Layout, v) orelse return error.UnknownPlacementGrid;
            continue;
        }
        if (src.eq(flag, "--probe")) {
            if (options.probe != null) return error.RepeatedOption;
            options.probe = try @import("core/probe.zig").Probe.parse(try jsonFile(a, io, v));
            continue;
        }
        if (src.eq(flag, "--roster")) {
            options.roster = try jsonFile(a, io, v);
            if (!options.roster.exists()) return error.InvalidRoster;
            continue;
        }
        if (src.eq(flag, "--waves")) {
            options.wave_overrides = try jsonFile(a, io, v);
            continue;
        }
        if (src.eq(flag, "--hero")) options.hero = v else if (src.eq(flag, "--difficulty")) options.difficulty = v else if (src.eq(flag, "--mode")) options.mode = v else if (src.eq(flag, "--seed")) options.seed = try std.fmt.parseInt(i32, v, 10) else if (src.eq(flag, "--start-round")) options.start_round = try std.fmt.parseInt(u32, v, 10) else if (src.eq(flag, "--end-round")) options.end_round = try std.fmt.parseInt(u32, v, 10) else if (src.eq(flag, "--export")) export_path = v else return error.InvalidArguments;
    }
    options.knowledge = knowledge.items;
    options.powers = powers.items;
    const cwd = Io.Dir.cwd();
    const game = try cwd.openDir(io, args[1], .{});
    defer game.close(io);
    const g = try data.Game.load(a, io, game);
    const raw = try data.Scene.load(a, io, game, &g, options.map);
    const base = try models(a, io, args[0], game);
    var setup = preset.Setup.load(a, &base, &g, &raw, options) catch |err| {
        if (err == error.UnsupportedMapMechanics) {
            const map = try scene.Map.load(a, &raw, options.map, src.eq(options.mode, "Reverse"));
            for (map.issues.items) |issue| std.log.err("{s}: {s}", .{ options.map, issue });
        }
        return err;
    };
    try @import("assets/compiler.zig").populate(a, &base, &setup);
    const ingest = @import("ingest.zig");
    const catalog = try ingest.compile(a, setup.snapshot, setup.models);
    const bytes = try ingest.encode(a, &catalog);
    defer std.heap.page_allocator.free(bytes);
    if (export_path) |path| {
        try cwd.createDir(io, path, .default_dir);
        errdefer cwd.deleteDir(io, path) catch {};
        const dir = try cwd.openDir(io, path, .{});
        defer dir.close(io);
        try saveJson(a, io, dir, "snapshot.json", setup.snapshot);
        errdefer dir.deleteFile(io, "snapshot.json") catch {};
        try saveJson(a, io, dir, "models.json", setup.models);
        errdefer dir.deleteFile(io, "models.json") catch {};
        try save(io, dest, bytes);
    } else try save(io, dest, bytes);
    const ns = Io.Clock.awake.now(io).nanoseconds - start.nanoseconds;
    try line(w, .{
        .file = dest,
        .map = options.map,
        .difficulty = options.difficulty,
        .mode = options.mode,
        .hero = options.hero,
        .seed = options.seed,
        .families = catalog.data.shop.len,
        .profiles = catalog.data.profiles.len,
        .layers = catalog.data.setup.layers.len,
        .rounds = catalog.data.rounds.len,
        .firstGeneratedRound = if (catalog.data.freeplay.first == 0) null else catalog.data.freeplay.first,
        .snapshotHash = catalog.data.snapshot_hash,
        .modelsHash = catalog.data.models_hash,
        .bytes = bytes.len,
        .seconds = @as(f64, @floatFromInt(ns)) / 1e9,
    });
}

fn jsonFile(a: Allocator, io: Io, path: Text) !output.Node {
    return @import("ingest.zig").parse(a, try Io.Dir.cwd().readFileAlloc(io, path, a, .limited(128 * 1024 * 1024)));
}

pub fn roster(a: Allocator, io: Io, args: []const [:0]const u8, w: *Io.Writer) !void {
    const snapshot = try jsonFile(a, io, args[0]);
    const observed = try jsonFile(a, io, args[1]);
    const mask = try @import("assets/roster.zig").capture(a, snapshot, observed);
    try saveJson(a, io, .cwd(), args[2], mask);
    try line(w, .{ .file = args[2], .towers = (try mask.get("towers").keys()).len, .upgrades = (try mask.get("upgrades").keys()).len });
}

pub fn importModels(a: Allocator, io: Io, args: []const [:0]const u8, w: *Io.Writer) !void {
    const snapshot = try jsonFile(a, io, args[0]);
    const observed = try jsonFile(a, io, args[1]);
    const settings = if (args.len == 4) try jsonFile(a, io, args[3]) else output.object();
    const result = try @import("assets/observer.zig").profile(a, snapshot, observed, settings);
    const validated = try @import("ingest.zig").compile(a, snapshot, result);
    try saveJson(a, io, .cwd(), args[2], result);
    try line(w, .{
        .file = args[2],
        .map = validated.data.map,
        .profiles = validated.data.profiles.len,
        .layers = validated.data.setup.layers.len,
        .excludedTowers = result.get("excludedTowers").v,
        .modelsHash = validated.data.models_hash,
    });
}

// Standalone object roots must never import main.zig, even for unused
// declarations. Zig includes every file import in the object cache key.
const cli = @import("core/cli.zig");
pub const assetMain = cli.entryPoint(command);
pub const catalogMain = cli.entryPoint(@import("offline/preview.zig").command);

pub fn isAssetCommand(name: []const u8) bool {
    for ([_][]const u8{ "schema", "models", "scenes", "assemble", "roster", "audit-models", "import-models", "pack" }) |cmd| {
        if (std.mem.eql(u8, name, cmd)) return true;
    }
    return false;
}

pub fn command(init: std.process.Init, args: []const [:0]const u8, w: *Io.Writer) !void {
    const a = init.arena.allocator();
    const io = init.io;
    if (std.mem.eql(u8, args[1], "schema")) {
        if (args.len != 5) return error.InvalidArguments;
        try schema(a, io, args[2], args[3], args[4], w);
        return w.flush();
    }
    if (std.mem.eql(u8, args[1], "models")) {
        if (args.len < 4) return error.InvalidArguments;
        try inspect(a, io, args[2], args[3], args[4..], w);
        return w.flush();
    }
    if (std.mem.eql(u8, args[1], "scenes")) {
        if (args.len < 3 or args.len > 4) return error.InvalidArguments;
        try scenes(a, io, args[2], if (args.len == 4) args[3] else null, w);
        return w.flush();
    }
    if (std.mem.eql(u8, args[1], "assemble")) {
        try assemble(a, io, args[2..], w);
        return w.flush();
    }
    if (std.mem.eql(u8, args[1], "audit-models")) {
        return @import("model_audit.zig").audit(init, args[1..], w);
    }
    if (std.mem.eql(u8, args[1], "roster")) {
        if (args.len != 5) return error.InvalidArguments;
        try roster(a, io, args[2..], w);
        return w.flush();
    }
    if (std.mem.eql(u8, args[1], "import-models")) {
        if (args.len < 5 or args.len > 6) return error.InvalidArguments;
        try importModels(a, io, args[2..], w);
        return w.flush();
    }
    if (std.mem.eql(u8, args[1], "pack")) {
        if (args.len != 5) return error.InvalidArguments;
        const cwd = Io.Dir.cwd();
        const start = Io.Clock.awake.now(io);
        const snapshot = try cwd.readFileAlloc(io, args[2], a, .limited(128 * 1024 * 1024));
        const model_bytes = try cwd.readFileAlloc(io, args[3], a, .limited(128 * 1024 * 1024));
        const out = try @import("ingest.zig").pack(snapshot, model_bytes);
        defer std.heap.page_allocator.free(out);
        try save(io, args[4], out);
        const elapsed = Io.Clock.awake.now(io).nanoseconds - start.nanoseconds;
        try line(w, .{ .file = args[4], .bytes = out.len, .seconds = @as(f64, @floatFromInt(elapsed)) / 1e9 });
        return w.flush();
    }
    return error.UnknownMode;
}
