//! DroneSupport and DroneSwarm share a child attack and movement format.
//! The separate UAV launcher grants detection and upgrades into a UCAV.
const graph = @import("graph.zig");
const air = @import("air.zig");
const out = @import("output.zig");
const Compiler = @import("compiler.zig").Compiler;
const Record = graph.Record;
const Node = out.Node;

fn offsets(c: *const Compiler, q: Record, x: out.Text, y: out.Text) !Node {
    const xs = try q.values(x);
    const ys = try q.values(y);
    if (xs.len != ys.len) return error.InvalidDroneMarkers;
    var items = out.array(c.a);
    for (xs, ys) |dx, dy| try out.add(c.a, &items, .{ .x = dx, .y = dy });
    return items;
}

pub fn fleet(c: *const Compiler, q: Record, duration: i32, end_radius: f32) !Node {
    const t = try q.require("droneModel");
    const idle = try t.behavior("DroneIdleModel") orelse return error.MissingDroneIdle;
    var unit = try air.deploy(c, t);
    try out.put(c.a, &unit, "duration", duration);
    return out.node(c.a, .{
        .kind = "swarm",
        .unit = unit,
        .count = q.value("count"),
        .clearance = t.value("radius"),
        .end_radius = end_radius,
        .delay = try q.frames("spawnDelay"),
        .ignore = try q.frames("ignoreTargetingTime"),
        .start = try offsets(c, q, "spawnMarkerStartsX", "spawnMarkerStartsY"),
        .end = try offsets(c, q, "spawnMarkerEndsX", "spawnMarkerEndsY"),
        .idle = .{
            .low = try idle.frames("idleRepositionTimeMin"),
            .high = try idle.frames("idleRepositionTimeMax"),
            .return_after = try idle.frames("outOfRangeRepositionTime"),
        },
    });
}

pub fn aircraft(c: *const Compiler, attack: Record, traits: *Node) !bool {
    const w = try attack.only("weapons") orelse return false;
    const p = try w.require("projectile");
    const create = try p.behavior("CreateTowerModel") orelse return false;
    const unit = try create.require("tower");
    const detect = try unit.behavior("VisibilitySupportModel") orelse return false;
    if (!detect.truth("isGlobal") or !detect.value("mutatorId").is("EtienneUAV")) return false;
    if (unit.value("baseId").is("UCAVPerma") or @import("source.zig").eq(unit.name(), "UCAVPerma")) {
        try out.put(c.a, traits, "permanent", try air.deploy(c, unit));
    }
    try out.append(c.a, traits, "buffs", .{
        .kind = "visibility",
        .name = detect.value("mutatorId"),
        .value = 1,
        .own = true,
        .everywhere = true,
    });
    return true;
}
