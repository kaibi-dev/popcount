//! Convert verified simulator traces to the browser's inspectable format.
//! Requests share an immutable catalog. Each replay owns a fresh match.
const std = @import("std");
const common = @import("common.zig");
const Text = common.Text;
const Node = common.Node;
const out = common.out;
const Allocator = std.mem.Allocator;
const Catalog = @import("../catalog/catalog.zig").Catalog;
const sim = @import("../sim/match.zig");
const observe = @import("../replay/observe.zig");
const Decision = @import("../actions/command.zig").Decision;
const View = @import("../actions/decisions.zig").View;
const Trace = @import("../offline/rollout.zig").Trace;
const Film = @import("film.zig").Film;
const max_steps = 512;

fn extent(width: *f64, points: Node) !void {
    for (try points.list()) |row| {
        const p = try @import("../ingest/json.zig").point(row);
        width.* = @max(width.*, @max(@abs(p.x), @as(f64, @abs(p.y)) * 1.43) + 12);
    }
}

pub const Scene = struct {
    catalog: *Catalog,
    meta: Node,
    name: Text,
    lanes: []const usize,
    layout: Node,
    towers: Node,
    models: Node,

    pub fn open(a: Allocator, bytes: Text) !Scene {
        var raw: Text = undefined;
        const catalog = try @import("../catalog/archive.zig").openWithMetadata(bytes, &raw);
        errdefer catalog.release();
        const info = try Node.parse(a, raw);
        const meta = try info.need("meta");
        var layout = try out.copy(a, try info.need("layout"));
        const paths = try layout.items("paths");
        const lanes = try a.alloc(usize, catalog.data.lanes.len);
        for (lanes, catalog.data.lanes) |*index, name| {
            for (paths, 0..) |p, i| {
                if (p.get("pathId").is(name)) {
                    index.* = i;
                    break;
                }
            } else return error.MissingLane;
        }
        var width: f64 = 100;
        for (paths) |p| try extent(&width, p.get("points"));
        const stats = try info.need("stats");
        var towers = out.object();
        for (try info.items("items")) |item| {
            const tower = try item.str("tower");
            const sites = info.get("grid").get(tower);
            try extent(&width, sites);
            var offer = try out.copy(a, item);
            const model = stats.get(try item.str("model"));
            if (model.exists()) try out.update(a, &offer, model);
            try out.put(a, &towers, tower, offer);
        }
        try out.put(a, &layout, "bounds", [4]f64{ -width, -width * 0.7, width, width * 0.7 });
        return .{
            .catalog = catalog,
            .meta = meta,
            .lanes = lanes,
            .layout = layout,
            .towers = towers,
            .models = stats,
            .name = try std.fmt.allocPrint(a, "{s} · {s}", .{ try meta.str("map"), try meta.str("patch") }),
        };
    }

    pub fn render(scene: *const Scene, a: Allocator, request: Node, w: *std.Io.Writer) !void {
        if (request.v != .object or try request.value(usize, "scenario", 0) != 0) return error.UnknownScenario;
        const source = request.get("trace");
        const native = source.has("snapshot");
        const data = &scene.catalog.data;
        const seed = try source.value(i32, "seed", data.setup.seed);
        const rows = try source.items("steps");
        const count = try request.value(usize, "count", rows.len);
        if (rows.len > max_steps or count > rows.len) return error.InvalidDecisionIndex;
        const m = try sim.Match.create(scene.catalog, seed);
        defer m.destroy();
        var start = m.tick;
        if (native) {
            const trace = try std.json.parseFromValueLeaky(Trace, a, source.v, .{});
            try trace.verify(scene.catalog, a);
            start = trace.steps[0].tick orelse m.tick;
        } else if (source.exists()) {
            if (try source.read(u32, "schema") != 1 or source.get("steps").v != .array or
                !common.equal(source.get("meta"), scene.meta)) return error.DifferentCatalog;
            start = try source.value(u32, "startTick", m.tick);
        }
        if (start < m.tick) return error.InvalidTiming;
        if (start != m.tick) try m.advance(start - m.tick, false);
        var film = Film{ .a = a, .m = m, .lanes = scene.lanes };
        defer film.deinit();
        try film.begin();
        const initial = try summary(a, m);
        var steps = out.array(a);
        if (!source.exists()) {
            while (true) {
                const view = try View.read(m);
                if (view.count == 0) break;
                const decision = Decision.from(data, view.actions[view.greedy]);
                try append(&film, &steps, try encoded(a, decision), try explanation(a, m, view), null, .{});
            }
        } else {
            if (!native and !common.equal(source.get("initial"), initial)) return error.InitialMismatch;
            for (rows[0..count], 0..) |row, i| {
                const timed = native and row.has("tick");
                const stop = if (timed)
                    try (if (i + 1 < rows.len) rows[i + 1] else source.get("result")).read(u32, "tick")
                else
                    try row.read(?u32, "until");
                const policy = if (native) try out.node(a, .{ .name = if (timed) @as(Text, "Timed trace") else "Native trace" }) else row.get("policy");
                const expected = if (native) Node{} else try row.need("after");
                try append(&film, &steps, try row.need("action"), policy, stop, expected);
            }
        }
        if (request.has("action")) {
            if (m.active) return error.ChooseAnIdleBoundary;
            try append(&film, &steps, try request.need("action"), try out.node(a, .{ .name = "Human" }), null, .{});
        }
        try std.json.Stringify.value(.{
            .trace = .{ .schema = 1, .meta = scene.meta.v, .seed = seed, .startTick = start, .initial = initial.v, .steps = steps.v },
            .frames = film.frames.items,
            .ends = film.ends.items,
            .stride = film.stride,
            .scenario = 0,
            .scenarios = [1]Text{scene.name},
            .layout = scene.layout.v,
            .towers = scene.towers.v,
            .models = scene.models.v,
            .waves = data.end,
            .previewEnd = data.start + data.rounds.len - 1,
        }, .{ .emit_null_optional_fields = false }, w);
    }
};

fn summary(a: Allocator, m: *sim.Match) !Node {
    // The next observation invalidates the engine's borrowed bytes.
    const bytes = try a.dupe(u8, try observe.state(m));
    return common.summary(a, try Node.parse(a, bytes));
}

fn encoded(a: Allocator, q: Decision) !Node {
    return Node.parse(a, try std.json.Stringify.valueAlloc(a, q, .{ .emit_null_optional_fields = false }));
}

fn append(film: *Film, steps: *Node, action: Node, policy: Node, stop: ?u32, expected: Node) !void {
    if ((try steps.list()).len >= max_steps) return error.TooManyDecisions;
    const decision = try Decision.parse(action);
    try film.step(try decision.action(film.m.data()), stop);
    const after = try summary(film.a, film.m);
    if (expected.exists() and !common.equal(expected, after)) return error.ReplayMismatch;
    var row = try out.node(film.a, .{ .action = action, .after = after });
    if (policy.exists()) try out.put(film.a, &row, "policy", policy);
    if (stop) |t| try out.put(film.a, &row, "until", t);
    try out.add(film.a, steps, row);
}

fn explanation(a: Allocator, m: *sim.Match, view: View) !Node {
    var info = try out.node(a, .{ .name = "Greedy", .legalCount = view.count });
    const op: sim.Op = @fromBackingInt(view.actions[view.greedy].op);
    if (op != .place) {
        const reason: Text = if (op == .start) "No affordable builds on the grid." else "First affordable level or upgrade in mask order.";
        try out.put(a, &info, "summary", reason);
        return info;
    }
    const Ranked = struct { index: usize, score: f32 };
    var top: [8]Ranked = undefined;
    var count: usize = 0;
    for (view.choices[0..view.count], 0..) |choice, index| {
        if (view.actions[index].op != @backingInt(sim.Op.place)) continue;
        const score = choice.coverage / @max(1, choice.cost);
        var pos = count;
        while (pos != 0 and top[pos - 1].score < score) : (pos -= 1) {
            if (pos < top.len) top[pos] = top[pos - 1];
        }
        if (pos < top.len) {
            top[pos] = .{ .index = index, .score = score };
            count = @min(count + 1, top.len);
        }
    }
    var candidates = out.array(a);
    for (top[0..count]) |rank| {
        const action = Decision.from(m.data(), view.actions[rank.index]);
        try out.add(a, &candidates, .{ .action = try encoded(a, action), .score = rank.score });
    }
    try out.extend(a, &info, .{ .metric = "Coverage per coin", .candidates = candidates });
    return info;
}
