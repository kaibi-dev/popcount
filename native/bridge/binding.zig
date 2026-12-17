//! Unity scene references and runtime object IDs belong to different sessions.
//! Bind only objects observed by BloonsAgent's map operation. A matching
//! numeric ID alone is never evidence of identity.
const std = @import("std");
const common = @import("common.zig");
const commands = @import("commands.zig");
const out = common.out;
const Node = common.Node;
const Text = common.Text;
const Allocator = std.mem.Allocator;

fn geometry(a: Allocator, snapshot: Node, backend: Text) !Node {
    const meta = snapshot.get("meta");
    const map = try snapshot.need("geometry");
    if (try snapshot.read(u32, "schema") != 1 or !meta.get("backend").is(backend) or
        !map.get("map").is(try meta.str("map")) or !snapshot.get("geometryHash").is(try common.digest(a, map)))
        return error.UnverifiedGeometry;
    return map;
}

fn runtimeId(scene: Node, actual: Node, op: commands.Op, id: i64) !u32 {
    const group: Text = if (op == .remove) "obstacles" else "gizmos";
    var source: ?Node = null;
    for (try scene.items(group)) |row| {
        if (try row.read(i64, "id") != id) continue;
        if (source != null) return error.AmbiguousSceneId;
        source = row;
    }
    const item = source orelse return error.UnknownSceneId;
    if (try item.flag("offlineOnly") or (op == .gizmo and !item.get("kind").is("gizmo"))) return error.OfflineOnlyControl;
    const name = try item.str("name");
    if (name.len == 0) return error.UnnamedMapObject;
    const x = try item.read(f64, "x");
    const y = try item.read(f64, "y");
    var found: ?Node = null;
    for (try actual.items(group)) |row| {
        if (!row.get("name").is(name) or @abs(try row.read(f64, "x") - x) >= 0.01 or
            @abs(try row.read(f64, "y") - y) >= 0.01) continue;
        if (found != null) return error.AmbiguousMapObject;
        found = row;
    }
    const live = found orelse return error.MissingMapObject;
    if (!common.equal(try item.need("price"), try live.need("price"))) return error.MapPriceChanged;
    return live.read(u32, "id");
}

fn bind(a: Allocator, scene: Node, actual: Node, plan: Node) !Node {
    var bound = out.array(a);
    var changed = false;
    const steps = try plan.list();
    if (steps.len == 0 or steps.len > 128) return error.InvalidPlanLength;
    for (steps) |step| {
        const op = try step.read(commands.Op, "op");
        if (op != .remove and op != .gizmo) {
            try out.add(a, &bound, step);
            continue;
        }
        var row = try out.copy(a, step);
        const id = try runtimeId(scene, actual, op, try step.read(i64, "id"));
        try out.put(a, &row, "id", id);
        try out.add(a, &bound, row);
        changed = true;
    }
    if (!changed) return error.NoMapOperations;
    return bound;
}

pub fn run(c: common.Context, args: []const Text) !void {
    if (args.len != 3 and (args.len != 5 or !common.eq(args[3], "--out"))) return error.InvalidArguments;
    if (args.len == 5) try c.checkNew(args[4]);
    const offline = try c.file(args[0]);
    const capture = try c.file(args[1]);
    const scene = try geometry(c.a, offline, "popcount-catalog");
    const actual = try geometry(c.a, capture, "bloons-agent");
    const left = offline.get("meta");
    const right = capture.get("meta");
    for ([_]Text{ "patch", "source", "revision", "map", "difficulty" }) |key| {
        if (!(try left.need(key)).is(try right.str(key))) return error.DifferentMap;
    }
    if (!common.equal(left.get("customMapCode"), right.get("customMapCode"))) return error.DifferentMap;
    const translated = try bind(c.a, scene, actual, try c.file(args[2]));
    const plan = try commands.Plan.parse(c.a, translated, try capture.get("state").read(u32, "round"));
    if (args.len == 5) {
        try c.save(args[4], plan.commands);
        return c.line(.{ .file = args[4], .steps = plan.steps.len, .geometryHash = try capture.str("geometryHash") });
    }
    return c.line(plan.commands);
}

test "scene IDs never transfer by coincidence or through an ambiguous or offline-only map control" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const scene = try Node.parse(a,
        \\{"obstacles":[{"id":5,"name":"Rock","x":1,"y":2,"price":20}],"gizmos":[{"id":11,"kind":"click","offlineOnly":true}]}
    );
    var actual = try Node.parse(a,
        \\{"obstacles":[{"id":5,"name":"Rock","x":1,"y":33,"price":20},{"id":9,"name":"Rock","x":1,"y":2,"price":20}]}
    );
    try std.testing.expectEqual(9, try runtimeId(scene, actual, .remove, 5));
    try std.testing.expectError(error.OfflineOnlyControl, runtimeId(scene, actual, .gizmo, 11));
    try out.append(a, &actual, "obstacles", .{ .id = 10, .name = "Rock", .x = 1, .y = 2, .price = 20 });
    try std.testing.expectError(error.AmbiguousMapObject, runtimeId(scene, actual, .remove, 5));
}
