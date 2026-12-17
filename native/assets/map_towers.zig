//! Three solo scene actions own PowerModel.tower records. These hidden
//! families share placement and binding, with no inventory or shop grant.
const std = @import("std");
const src = @import("source.zig");
const scene = @import("scene.zig");
const out = @import("output.zig");
const data = @import("data.zig");
const graph = @import("graph.zig");
const Compiler = @import("compiler.zig").Compiler;
const Map = scene.Map;
const Node = out.Node;
const Text = out.Text;
const id = data.id;

fn marker(m: *Map, ref: Node) ![2]f32 {
    const p = try m.world(try m.transform(try id(ref)), null);
    return .{ p[0], -p[2] };
}
fn area(m: *Map, ref: Node) !u32 {
    return m.area_index.get(try id(ref)) orelse error.UnknownMapArea;
}

pub fn compile(m: *Map, row: Node) !Node {
    var q = try out.node(m.a, .{
        .name = try row.str("towerId"),
        .delay = @as(u32, @intFromFloat(try row.read(f32, "delay") * 60)),
        .force = try data.truth(row, "forceReleaseMarker"),
        .position = try marker(m, row.get("preferredReleaseMarker")),
        .reverse = try marker(m, row.get("preferredReverseReleaseMarker")),
        .angle = try row.read(f32, "rotationY"),
        .minimum = try row.read(f32, "minDistance"),
        .maximum = try row.read(f32, "maxDistance"),
        .step = try row.read(f32, "pointDistance"),
        .reach = try row.read(f32, "idealDistanceWithinTrack"),
    });
    for (m.rows.items) |k| {
        const cls = m.scene.kind(k);
        if (src.eq(cls, "EncryptedTrigger")) {
            const r = try m.scene.get(k);
            var graves = out.array(m.a);
            var cells = out.array(m.a);
            for ([_]Text{ "primaryGrave", "militaryGrave", "magicGrave", "supportGrave" }) |field| try out.add(m.a, &graves, try area(m, r.get(field)));
            for ([_]Text{ "primaryArea", "militaryArea", "magicArea", "supportArea", "militaryWaterArea", "middleArea" }) |field| try out.add(m.a, &cells, try area(m, r.get(field)));
            try out.put(m.a, &q, "crypt", .{ .graves = graves, .cells = cells });
        } else if (src.eq(cls, "OnProjectileHitTrigger")) {
            const r = try m.scene.get(k);
            if (!r.get("projectileChipTag").is("ChipCaveMonkey")) return error.UnknownMapChip;
            const min = try r.read(u32, "hitRangeMin");
            if (min != try r.read(u32, "hitRangeMax")) continue;
            try out.put(m.a, &q, "chip", .{
                .position = try marker(m, r.get("collisionMarker")),
                .radius = try r.read(f32, "collisionRadius"),
                .required = min,
            });
        }
    }
    return q;
}

pub fn tower(g: *const graph.Graph, spec: Node) !graph.Record {
    const power = try g.named("powers", try spec.str("name"));
    return power.require("tower");
}

fn projectile(c: *const Compiler, p: graph.Record, statue: bool) !Node {
    var raw = try c.shot(p, null, 0);
    if (statue) {
        // Motion and projectile purchases are managed by the statue, not a
        // generic seek component. Resolve its damage and lifetime normally.
        for ([_]Text{ "TrackTargetOrOrbitTowerModel", "UpgradeableProjectileModel" }) |kind|
            try out.put(c.a, &raw, "behaviors", try out.without(c.a, raw.get("behaviors"), kind));
    }
    return @import("projectile.zig").resolve(c.a, raw, 0);
}

fn special(c: *const Compiler, t: graph.Record) !Node {
    const a = c.a;
    const statue = t.value("baseId").is("DungeonStatue");
    if (!statue and !t.value("baseId").is("SpookyCreature")) return error.UnknownMapTower;
    var spec = out.object();
    var attacks = try t.list();
    while (try attacks.next()) |attack| {
        if (!attack.has("weapons")) continue;
        const w = try attack.only("weapons") orelse return error.InvalidMapTower;
        const rate = try w.frames("rate");
        if (try attack.behavior("TargetGrapplableModel") != null) {
            const hook = try @import("active.zig").hookSpec(c, attack);
            if (!hook.exists()) return error.InvalidGrapple;
            try out.extend(a, &spec, .{ .hook = hook, .reload = rate });
            continue;
        }
        if (!w.truth("fireWithoutTarget")) return error.InvalidMapTower;
        const p = try w.require("projectile");
        try out.extend(a, &spec, .{
            .payload = try projectile(c, p, statue),
            .interval = rate,
            .offset = .{ w.value("ejectX"), w.value("ejectY"), w.value("ejectZ") },
        });
        if (statue) {
            const tracking = try p.behavior("TrackTargetOrOrbitTowerModel") orelse return error.InvalidMapTower;
            var orbit = try out.fields(a, tracking, &.{
                "maxTargetRange", "rotation", "minimumSpeed", "maximumSpeed", "acceleration", "accelerateInAngle", "startDeceleratingIfAngleGreaterThan", "orbitSpeed", "orbitDistance", "orbitTolerance", "bloonTagFilter",
            });
            try out.put(a, &orbit, "searchDelay", try tracking.frames("searchDelay"));
            const manager = try w.behavior("HasUpgradeableProjectilesModel") orelse return error.MissingMapUpgrade;
            var upgrades = out.array(a);
            var list = try manager.children("projectiles");
            var previous = p;
            while (try list.next()) |item| {
                if (item.id == p.id) continue;
                const offer = try previous.behavior("UpgradeableProjectileModel") orelse return error.MissingMapUpgrade;
                try out.add(a, &upgrades, .{ .cost = offer.value("cost"), .payload = try projectile(c, item, true) });
                previous = item;
            }
            try out.extend(a, &spec, .{ .tracking = orbit, .upgrades = upgrades });
        }
    }
    // The autonomous device fires in map order, so this profile has no
    // player-selectable targeting cycle. Its payload is still a real attack.
    return out.node(a, .{
        .range = t.value("range"),
        .targets = out.array(a),
        .unarmed = true,
        .upgrades = out.array(a),
        .traits = out.object(),
        .mapActor = spec,
    });
}

pub fn attach(c: *const Compiler, models: Node, towers: *Node, edges: *Node) !void {
    const spec = models.get("routing").get("script").get("power");
    if (!spec.exists()) return;
    const t = try tower(c.g, spec);
    errdefer std.log.err("Cannot compile map tower {s} (record {d})", .{ t.name(), t.id });
    var profile = if (t.value("baseId").is("CaveMonkey")) try @import("resolve.zig").profile(c.a, try c.tower(t)) else try special(c, t);
    try out.put(c.a, &profile, "blockSelling", t.value("blockSelling"));
    try out.put(c.a, towers, t.name(), profile);
    try out.put(c.a, edges, t.name(), out.array(c.a));
}
