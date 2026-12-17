//! Compare installed model records after applying an explicit preset to an
//! independent numeric observer export. This tool never runs a game or wave.
const std = @import("std");
const assets = @import("assets.zig");
const source = @import("assets/source.zig");
const common = @import("bridge/common.zig");
const Report = @import("bridge/model_diff.zig").Report;
const Text = common.Text;
const Node = common.Node;
const out = common.out;
const eq = common.eq;
const Io = std.Io;
const Context = common.Context;
const Allocator = common.Allocator;
const Setup = assets.preset.Setup;
const usage =
    \\model_audit LAYOUT GAME MAP OBSERVER [--snapshot FILE] [--details FILE] [--examples N] [--strict] [--source]
    \\            [--difficulty NAME] [--mode NAME] [--hero NAME] [--seed INT] [--knowledge ID]... [--roster FILE]
    \\
;

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    var buf: [64 * 1024]u8 = undefined;
    var output: Io.File.Writer = .init(.stdout(), init.io, &buf);
    try audit(init, args, &output.interface);
}

pub fn audit(init: std.process.Init, args: []const [:0]const u8, w: *Io.Writer) !void {
    const a = init.arena.allocator();
    const c = Context{ .a = a, .io = init.io, .w = w, .env = init.environ_map };
    defer c.w.flush() catch {};
    if (args.len == 1 or eq(args[1], "--help")) return c.w.writeAll(usage);
    if (args.len < 5) return error.InvalidArguments;
    const observer = try c.file(args[4]);
    if (try observer.read(u32, "schema") != 1 or !observer.get("version").is(source.version) or
        !observer.get("map").is(args[3]) or observer.get("errors").nonempty()) return error.IncompatibleObserver;
    var options = assets.preset.Options{
        .map = args[3],
        .mode = try observer.str("mode"),
        .difficulty = try observer.str("difficulty"),
        .seed = try observer.value(i32, "seed", 0),
    };
    var snapshot = Node{};
    var knowledge: std.ArrayList(Text) = .empty;
    var details: ?Text = null;
    var strict = false;
    var r = Report{ .c = c };
    var it = common.Args{ .list = args[5..] };
    while (it.next()) |key| {
        if (eq(key, "--knowledge")) {
            try knowledge.append(a, try it.value());
        } else if (eq(key, "--roster")) {
            options.roster = try c.file(try it.value());
            if (!options.roster.exists()) return error.InvalidRoster;
        } else if (eq(key, "--snapshot")) {
            snapshot = try c.file(try it.value());
        } else if (eq(key, "--details")) {
            details = try it.value();
        } else if (eq(key, "--examples")) {
            r.examples = try std.fmt.parseInt(u8, try it.value(), 10);
        } else if (eq(key, "--hero")) {
            options.hero = try it.value();
        } else if (eq(key, "--mode")) {
            options.mode = try it.value();
        } else if (eq(key, "--difficulty")) {
            options.difficulty = try it.value();
        } else if (eq(key, "--seed")) {
            options.seed = try std.fmt.parseInt(i32, try it.value(), 10);
        } else if (eq(key, "--source")) r.source_view = true else if (eq(key, "--strict")) strict = true else return error.InvalidArguments;
    }
    options.knowledge = knowledge.items;
    if (snapshot.exists()) {
        const meta = try snapshot.need("meta");
        if (try snapshot.read(u32, "schema") != 1 or !meta.get("backend").is("bloons-agent") or !meta.get("patch").is(source.build) or
            !snapshot.get("geometryHash").is(try common.digest(a, try snapshot.need("geometry")))) return error.UnrelatedSnapshot;
        for ([_]Text{ "map", "difficulty", "mode" }) |key| if (!meta.get(key).is(try observer.str(key))) return error.UnrelatedSnapshot;
        if (options.hero == null) options.hero = try meta.read(?Text, "hero");
    }
    var detail_writer: Io.File.Writer = undefined;
    var detail_buf: [64 * 1024]u8 = undefined;
    const file = if (details) |path| blk: {
        try c.checkNew(path);
        const f = try common.cwd().createFile(c.io, path, .{ .exclusive = true });
        detail_writer = .init(f, c.io, &detail_buf);
        r.detail = &detail_writer.interface;
        break :blk f;
    } else null;
    defer if (file) |f| f.close(c.io);
    const game = try common.cwd().openDir(c.io, args[2], .{});
    defer game.close(c.io);
    const data = try assets.data.Game.load(a, c.io, game);
    const raw = try assets.data.Scene.load(a, c.io, game, &data, options.map);
    const graph = try assets.models(a, c.io, args[1], game);
    const setup = try Setup.load(a, &graph, &data, &raw, options);
    const compiler = try assets.Compiler.init(a, &graph, &setup);
    try settings(&r, &setup, observer, snapshot);
    try paths(&r, &setup, observer);
    try layers(&r, &compiler, &data, observer);
    try towers(&r, &compiler, observer);
    if (r.detail) |stream| try stream.flush();
    try r.write(setup.snapshot.get("meta"));
    try c.w.flush();
    if (strict and r.groups.count() != 0) return error.ModelMismatch;
}

fn settings(r: *Report, s: *const Setup, observed: Node, snapshot: Node) !void {
    const a = r.c.a;
    r.row(.settings);
    const game = s.snapshot.get("meta");
    const state = s.snapshot.get("state");
    for ([_]Text{ "map", "mode", "difficulty" }) |key| try r.compare(.settings, "preset", key, observed.get(key), game.get(key));
    for ([_]Text{ "startRound", "endRound" }) |key| try r.compare(.settings, "preset", key, observed.get(key), state.get(key));
    try r.compare(.settings, "preset", "sellMultiplier", observed.get("sellMultiplier"), s.models.get("sellMultiplier"));
    if (observed.has("prep")) {
        const prep = observed.get("prep");
        var compiled = s.models.get("preGamePrep");
        // Older observers did not report this behavior. An explicit null
        // in newer exports is an assertion that the behavior is absent.
        if (compiled.exists() and prep.exists() and prep.has("clearHits") != compiled.has("clearHits")) {
            compiled = try out.copy(a, compiled);
            if (prep.has("clearHits")) try out.put(a, &compiled, "clearHits", Node{}) else out.remove(&compiled, "clearHits");
        }
        try r.compare(.settings, "preset", "prep", prep, compiled);
    }
    const income = s.models.get("popIncome");
    for (try observed.items("income"), 1..) |v, n| {
        const number = try std.fmt.allocPrint(a, "{d}", .{n});
        if (!income.has(number)) continue;
        r.row(.income);
        try r.compare(.income, number, "multiplier", v, income.get(number));
    }
    if (!snapshot.exists()) return;
    try r.compare(.settings, "snapshot", "hero", snapshot.get("meta").get("hero"), game.get("hero"));
    const initial = snapshot.get("state");
    if (common.equal(initial.get("round"), state.get("round")) and !initial.get("towers").nonempty()) {
        for ([_]Text{ "availableCash", "shield", "lives" }) |key| try r.compare(.settings, "snapshot", key, initial.get(key), state.get(key));
    }
    try r.children(a, .shop, "shop", try snapshot.need("shop"), try s.snapshot.need("shop"), "tower");
    for (try snapshot.items("rounds")) |round| {
        const n = try round.read(u32, "round");
        const label = try std.fmt.allocPrint(a, "{d}", .{n});
        for (try s.snapshot.items("rounds")) |candidate| {
            if (try candidate.read(u32, "round") != n) continue;
            try r.fields(.rounds, label, round, candidate, &.{});
            break;
        } else try r.issue(.rounds, "round", .missing, label, round.get("round"), .{});
    }
}

fn paths(r: *Report, s: *const Setup, observed: Node) !void {
    const a = r.c.a;
    const routing = s.models.get("routing");
    const authored = r.source_view and s.authored_split.exists();
    const splitter = if (authored) try s.authored_split.str("name") else try std.fmt.allocPrint(a, "{s}SplitterModel", .{try routing.str("type")});
    try r.compare(.settings, "routing", "splitter", observed.get("splitter"), try out.node(a, splitter));
    var order = out.array(a);
    var table = out.object();
    for ([_]Text{ "paths", "linked" }) |key| for (try routing.items(key)) |lane| {
        const name = try lane.str("pathId");
        try out.put(a, &table, name, lane);
        if (eq(key, "paths")) try out.add(a, &order, name);
    };
    try r.compare(.settings, "routing", "order", observed.get("order"), if (authored) s.authored_split.get("order") else order);
    for ([_]Text{ "roundsPerPath", "currentRoundOffset", "doesNotLoop" }) |key| try r.compare(.settings, "routing", key, observed.get(key), routing.get(key));
    const routes = try @import("ingest/routes.zig").load(a, s.snapshot.get("geometry"), routing);
    for (try observed.items("paths")) |path| {
        const name = try path.str("pathId");
        var lane = table.get(name);
        if (!lane.exists()) {
            try r.issue(.paths, "pathId", .missing, name, path.get("pathId"), .{});
            continue;
        }
        // Native Path uses -1 for a junction without a spawn or leak.
        // Compiled routes retain numeric bounds for cache reconstruction.
        if (r.source_view and (lane.has("previous") or lane.has("next"))) {
            lane = try out.copy(a, lane);
            if (lane.has("previous")) try out.put(a, &lane, "spawnDist", -1);
            if (lane.has("next")) try out.put(a, &lane, "leakDist", -1);
        }
        try r.fields(.paths, name, path, lane, &.{"samples"});
        for (routes.lanes, routes.caches) |id, cache| {
            if (!eq(id, name)) continue;
            const points = try path.items("samples");
            try r.compare(.paths, name, "sampleCount", try out.node(a, points.len), try out.node(a, cache.count));
            const count = @min(points.len, cache.count);
            for (points[0..count], cache.points[0..count], 0..) |v, p, i| {
                const xy = try v.list();
                if (xy.len != 2) return error.InvalidPoint;
                var label: [512]u8 = undefined;
                const key = try std.fmt.bufPrint(&label, "{s}[{d}]", .{ name, i });
                r.row(.coordinates);
                try r.compare(.coordinates, key, "x", xy[0], try out.node(a, p.x));
                try r.compare(.coordinates, key, "y", xy[1], try out.node(a, p.y));
            }
            break;
        } else return error.MissingPathCache;
        out.remove(&table, name);
    }
    for (try table.keys()) |id| try r.issue(.paths, "pathId", .additional, id, .{}, table.get(id).get("pathId"));
}

fn layers(r: *Report, c: *const assets.Compiler, game: *const assets.data.Game, observed: Node) !void {
    // Observer.cs includes all non-boss models. Generate that set before
    // reading the observations so an extra variant also counts as a mismatch.
    const a = r.c.a;
    var roots = out.array(a);
    var layer = c.layers.by_name.valueIterator();
    while (layer.next()) |b| {
        if (try b.flag("isBoss")) continue;
        try out.add(a, &roots, .{ .bloon = b.name() });
        for (game.variants) |*d| if (try d.eligible(b.*)) {
            try out.add(a, &roots, .{ .bloon = try d.generatedName(a, b.name()) });
        };
    }
    const rows = try assets.bloons.load(a, c.g, c.rules, .{}, try out.node(a, .{ .entries = roots }), game.variants);
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    for (try observed.items("layers")) |item| {
        const name = try item.str("name");
        if ((try seen.getOrPut(a, name)).found_existing) return error.DuplicateLayer;
        const actual = rows.get(name);
        if (!actual.exists()) {
            try r.issue(.layers, "name", .missing, name, item.get("name"), .{});
            continue;
        }
        // Layer() exports the model's direct leakDamage. The simulator
        // stores this as leakPart before folding child contributions.
        try r.fields(.layers, name, item, actual, &.{"leakDamage"});
        try r.compare(.layers, name, "leakDamage", item.get("leakDamage"), actual.get("leakPart"));
    }
    for (try rows.keys()) |name| if (!seen.contains(name)) {
        try r.issue(.layers, "name", .additional, name, .{}, rows.get(name).get("name"));
    };
}

fn towers(r: *Report, c: *const assets.Compiler, observed: Node) !void {
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch.deinit();
    var temp = c.*;
    temp.a = scratch.allocator();
    for (try observed.items("towers")) |tower| {
        _ = scratch.reset(.retain_capacity);
        const name = try tower.str("name");
        const record = c.towers.get(name) catch {
            try r.issue(.towers, "name", .missing, name, tower.get("name"), .{});
            continue;
        };
        const raw = (if (r.source_view) @import("assets/observer_fields.zig").tower(&temp, record) else temp.tower(record)) catch |err| {
            if (err == error.OutOfMemory) return err;
            try r.issue(.towers, "compile", .unsupported, name, tower.get("name"), try out.node(temp.a, @errorName(err)));
            continue;
        };
        try r.fields(.towers, name, tower, raw, &.{ "attacks", "upgrades" });
        try r.children(temp.a, .upgrades, name, tower.get("upgrades"), raw.get("upgrades"), "upgrade");
        try r.children(temp.a, .attacks, name, tower.get("attacks"), raw.get("attacks"), "name");
    }
}
