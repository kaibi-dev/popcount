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

const Bounds = [4]f64;
const arena = Bounds{ -150, -116, 150, 116 };

fn areaBounds(a: Allocator, layout: *Node, catalog: *const Catalog) !?Bounds {
    const areas = try out.rows(layout, "areas");
    if (areas.len == 0) return null;
    const maps = catalog.data.maps;
    var bounds = Bounds{ 150, 116, -150, -116 };
    var base = false;
    for (areas, 0..) |*area, i| {
        // Layout is in source order. Placement is sorted by descending height
        // and reverse source order, including inactive regions.
        const height = if (i < maps.order.len and maps.order[i] < maps.regions.len)
            maps.regions[maps.order[i]].area.height
        else blk: {
            // Older catalogs without a map script retain only the active rings.
            const ring = try @import("../ingest/terrain.zig").ring(a, area.get("points"));
            for (catalog.data.setup.terrain.areas) |region| {
                if (std.mem.eql(u8, std.mem.sliceAsBytes(ring.edges), std.mem.sliceAsBytes(region.outer.edges))) break :blk region.height;
            }
            break :blk try area.value(f32, "height", 0);
        };
        try out.put(a, area, "height", height);
        if (base or try area.flag("isDisabled")) continue;
        if (area.get("name").is("AreaModel_BaseArea")) {
            base = true;
            bounds = .{ 150, 116, -150, -116 };
        }
        for (try area.items("points")) |row| {
            const p = try @import("../ingest/json.zig").point(row);
            bounds = .{ @min(bounds[0], p.x), @min(bounds[1], p.y), @max(bounds[2], p.x), @max(bounds[3], p.y) };
        }
    }
    bounds = .{ @max(bounds[0], arena[0]), @max(bounds[1], arena[1]), @min(bounds[2], arena[2]), @min(bounds[3], arena[3]) };
    return if (bounds[0] < bounds[2] and bounds[1] < bounds[3]) bounds else arena;
}

fn layers(a: Allocator, catalog: *const Catalog) !Node {
    var result = out.array(a);
    for (catalog.data.setup.layers, catalog.data.info) |layer, info| {
        try out.add(a, &result, .{
            .name = info.name,
            .base = info.base,
            .hp = layer.hp,
            .radius = layer.radius,
            .moab = layer.moab,
            .bad = layer.bad,
            .boss = layer.is_boss,
            .camo = layer.camo,
            .lead = layer.lead,
            .fortified = layer.fortified,
            .regrow = layer.grow_frames != 0 or std.mem.indexOf(u8, info.name, "Regrow") != null,
        });
    }
    return result;
}

pub const Scene = struct {
    catalog: *Catalog,
    meta: Node,
    name: Text,
    lanes: []const usize,
    layout: Node,
    towers: Node,
    models: Node,
    layer_info: Node,
    grid: Node,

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
        const bounds = try areaBounds(a, &layout, catalog);
        if (bounds == null) for (paths) |p| try extent(&width, p.get("points"));
        const stats = try info.need("stats");
        var towers = out.object();
        const items = try info.items("items");
        if (items.len != catalog.data.shop.len) return error.MismatchedShop;
        for (items, catalog.data.shop) |item, shop| {
            const tower = try item.str("tower");
            const sites = info.get("grid").get(tower);
            if (bounds == null) try extent(&width, sites);
            var offer = try out.copy(a, item);
            const model = stats.get(try item.str("model"));
            if (model.exists()) try out.update(a, &offer, model);
            if (!common.eq(tower, shop.name)) return error.MismatchedShop;
            const category: Text = switch (shop.category) {
                1 => "Primary",
                2 => "Military",
                4 => "Magic",
                8 => "Support",
                16 => "Hero",
                else => if (try item.flag("hero")) "Hero" else "Tower",
            };
            try out.extend(a, &offer, .{
                .shape = .{ .radius = shop.shape.radius, .width = shop.shape.width, .height = shop.shape.height },
                .category = category,
                .land = shop.land,
                .water = shop.water,
            });
            try out.put(a, &towers, tower, offer);
        }
        try out.put(a, &layout, "bounds", bounds orelse Bounds{ -width, -width * 0.7, width, width * 0.7 });
        return .{
            .catalog = catalog,
            .meta = meta,
            .lanes = lanes,
            .layout = layout,
            .towers = towers,
            .models = stats,
            .layer_info = try layers(a, catalog),
            .grid = info.get("sites"),
            .name = try std.fmt.allocPrint(a, "{s} · {s}", .{ try meta.str("map"), try meta.str("patch") }),
        };
    }

    pub fn render(scene: *const Scene, a: Allocator, request: Node, w: *std.Io.Writer) !void {
        return scene.renderWithScenarios(a, request, 0, &.{scene.name}, w);
    }

    pub fn renderWithScenarios(scene: *const Scene, a: Allocator, request: Node, scenario: usize, scenarios: []const Text, w: *std.Io.Writer) !void {
        if (request.v != .object or try request.value(usize, "scenario", scenario) != scenario) return error.UnknownScenario;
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
        const initial = try summary(&film);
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
            .scenario = scenario,
            .scenarios = scenarios,
            .layout = scene.layout.v,
            .mapStates = film.map_states.items,
            .towers = scene.towers.v,
            .models = scene.models.v,
            .layers = scene.layer_info.v,
            .waves = data.end,
            .previewEnd = data.start + data.rounds.len - 1,
        }, .{ .emit_null_optional_fields = false }, w);
    }
};

fn vertices(a: Allocator, ring: @import("../core/track.zig").Ring) !Node {
    var points = out.array(a);
    for (ring.edges) |edge| try out.add(a, &points, [2]f32{ edge[0], edge[1] });
    return points;
}

pub fn mapState(a: Allocator, m: *sim.Match, state: Node) !?Node {
    const spec = &m.data().maps;
    if (spec.obstacles.len + spec.controls.len + spec.events.len + spec.motions.len == 0) return null;
    var snapshot = try common.subset(a, state, &.{ "obstacles", "gizmos" });
    if (m.maps.dynamic()) {
        var patches = out.array(a);
        for (spec.order, 0..) |index, source| {
            const mode = m.maps.modes[index];
            const moving = m.maps.motion.polygons.len > 0 and m.maps.motion.polygons[index] != null;
            if (!moving and mode != .converted and (mode == .original) == spec.regions[index].enabled) continue;
            var patch = try out.node(a, .{ .index = source, .isDisabled = mode == .hidden });
            if (mode == .converted) {
                const s = m.maps.surfaces[index];
                const kind: Text = if (s.land) "land" else if (s.water) "water" else if (s.shallow) "shallowWater" else "unplaceable";
                try out.put(a, &patch, "type", kind);
            }
            if (moving and mode != .hidden) {
                const area = m.maps.areas[index];
                var holes = out.array(a);
                for (area.holes) |hole| try out.add(a, &holes, try vertices(a, hole));
                try out.extend(a, &patch, .{ .points = try vertices(a, area.outer), .holes = holes });
            }
            try out.add(a, &patches, patch);
        }
        var blockers = out.array(a);
        for (m.data().setup.terrain.circles) |c| try out.add(a, &blockers, .{ .x = c[0], .y = c[1], .radius = c[3] });
        try out.extend(a, &snapshot, .{ .patches = patches, .blockers = blockers });
    }
    return snapshot;
}

// Keep changing map details beside the film, outside the verified trace.
// Like tower summaries, each snapshot is indexed by completed decision.
fn summary(film: *Film) !Node {
    const a = film.a;
    const m = film.m;
    const bytes = try a.dupe(u8, try observe.state(m));
    const state = try Node.parse(a, bytes);
    if (try mapState(a, m, state)) |snapshot| {
        try film.map_states.append(a, snapshot.v);
    }
    return common.summary(a, state);
}

fn encoded(a: Allocator, q: Decision) !Node {
    return Node.parse(a, try std.json.Stringify.valueAlloc(a, q, .{ .emit_null_optional_fields = false }));
}

fn append(film: *Film, steps: *Node, action: Node, policy: Node, stop: ?u32, expected: Node) !void {
    if ((try steps.list()).len >= max_steps) return error.TooManyDecisions;
    const decision = try Decision.parse(action);
    try film.step(try decision.action(film.m.data()), stop);
    const after = try summary(film);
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
