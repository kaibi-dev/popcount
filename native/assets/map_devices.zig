//! Read a MapGizmo and its single simulation behavior. The companion
//! exposes Model.position.x/y directly, distinct from projected map space.
const std = @import("std");
const scene = @import("scene.zig");
const out = @import("output.zig");
const Map = scene.Map;
const Text = out.Text;
const Node = out.Node;
const eq = @import("source.zig").eq;
const id = @import("data.zig").id;

fn frames(row: Node, key: Text) !u32 {
    return @intFromFloat(try row.read(f32, key) * 60);
}
fn amount(row: Node, key: Text) !u32 {
    return @intFromFloat(try row.read(f32, key));
}
fn paths(m: *Map, row: Node, key: Text) !Node {
    var names = out.array(m.a);
    for (try row.items(key)) |ref| try out.add(m.a, &names, try m.objectName(try id(ref)));
    return names;
}

fn behavior(m: *Map, key: i64) !i64 {
    for (try (try m.gameObject(key)).items("m_Component")) |ref| {
        const k = try id(ref.get("component"));
        const cls = m.scene.kind(k);
        for ([_]Text{ "WorkshopReverseMotor", "WorkshopPowerCore", "TrickyTracksTrainController", "TrickyTracksTrainSender", "DarkDungeonsStatue" }) |name|
            if (eq(cls, name)) return k;
    }
    return error.UnknownGizmo;
}

pub fn compile(m: *Map, key: i64) !void {
    const t = try m.transform(key);
    const area = for (m.rows.items) |k| {
        if (eq(m.scene.kind(k), "Area") and try @import("map_actions.zig").beneath(m, k, t)) break k;
    } else return error.MissingGizmoArea;
    // MapGizmo.get_Def (18283a0). Average the raw first polygon, in
    // authored order, before Model adds its runtime type prefix.
    const polygons = try (try m.scene.get(area)).items("polygons");
    var x: f32 = 0;
    var y: f32 = 0;
    if (polygons.len != 0) {
        const points = try polygons[0].items("points");
        for (points) |p| {
            x += try p.read(f32, "x");
            y += try p.read(f32, "y");
        }
        if (points.len > 0) {
            const n: f32 = @floatFromInt(points.len);
            x /= n;
            y /= n;
        }
    }
    const k = try behavior(m, key);
    const cls = m.scene.kind(k);
    const row = try m.scene.get(k);
    var price: u32 = 0;
    var cooldown: u32 = 0;
    if (eq(cls, "WorkshopPowerCore") or eq(cls, "WorkshopReverseMotor")) {
        const core = eq(cls, "WorkshopPowerCore");
        price = try amount(row, "firstUseCost");
        cooldown = try frames(row, "duration");
        try out.add(m.a, &m.gizmos, .{
            .id = key,
            .kind = @as(Text, if (core) "core" else "motor"),
            .duration = cooldown,
            .increment = try amount(row, "costPerTimesUsed"),
            .roundCost = try amount(row, "roundCost"),
            .tier = try amount(row, "roundsPerCostTier"),
            .speed = try row.value(f32, "globalMapSpeedSet", 1),
            .enabled = try paths(m, row, "extendedPaths"),
            .disabled = try paths(m, row, "normalPaths"),
        });
    } else if (eq(cls, "TrickyTracksTrainController") or eq(cls, "TrickyTracksTrainSender")) {
        const sender = eq(cls, "TrickyTracksTrainSender");
        const controller = for (m.rows.items) |v| {
            if (eq(m.scene.kind(v), "TrickyTracksTrainController")) break try m.scene.get(v);
        } else return error.MissingTrainController;
        price = try amount(controller, "cost");
        cooldown = try frames(controller, "cooldown");
        try out.add(m.a, &m.gizmos, .{
            .id = key,
            .kind = @as(Text, if (sender) "sender" else "controller"),
            .duration = try frames(controller, "delay"),
            .increment = try amount(controller, "costIncrease"),
            .shot = if (sender) try @import("map_emissions.zig").train(m, controller, row) else @import("../catalog/model.zig").none,
        });
    } else if (eq(cls, "DarkDungeonsStatue")) {
        price = try amount(row, "cost");
        try out.add(m.a, &m.gizmos, .{ .id = key, .kind = "statue" });
        // HasUpgradeableProjectiles uses a tower selection menu action.
        // Reserve the scene's CreateTowerAction ID as an offline-only handle.
        try out.add(m.a, &m.controls, .{
            .id = try id(row.get("createStatueTower")),
            .name = "DungeonStatueProjectile",
            .x = x,
            .y = y,
            .kind = "projectile",
            .price = 0,
            .canUse = false,
            .offlineOnly = true,
        });
    } else return error.UnknownGizmo;
    try out.add(m.a, &m.controls, .{
        .id = key,
        .name = try std.fmt.allocPrint(m.a, "MapGizmoModel_{s}", .{try m.objectName(key)}),
        .areaName = try m.objectName(area),
        .x = x,
        .y = y,
        .kind = "gizmo",
        .price = price,
        .cooldown = cooldown,
        .canUse = eq(cls, "WorkshopPowerCore") or eq(cls, "WorkshopReverseMotor"),
        .offlineOnly = false,
    });
}
