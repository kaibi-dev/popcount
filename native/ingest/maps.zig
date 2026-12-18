//! Turn exported Unity object keys and source-order area indices into the
//! compact indices used by the match. No strings are compared on a tick.
const std = @import("std");
const json = @import("json.zig");
const terrain = @import("terrain.zig");
const map = @import("../catalog/types/maps.zig");
const events = @import("../catalog/types/map_events.zig");
const Node = json.Node;
const Allocator = std.mem.Allocator;

fn remap(indices: []const u32, index: u32) !u32 {
    if (index >= indices.len) return error.InvalidMapReference;
    return indices[index];
}
fn regions(a: Allocator, r: Node, indices: []const u32) ![]const u32 {
    const rows = try r.items("regions");
    const out = try a.alloc(u32, rows.len);
    for (rows, out) |v, *i| i.* = try remap(indices, try v.number(u32));
    return out;
}
fn target(items: anytype, id: i64) !u32 {
    for (items, 0..) |v, i| if (v.id == id) return @intCast(i);
    return error.InvalidMapReference;
}

const Routes = @import("routes.zig").Routes;
fn lane(routes: Routes, name: json.Text) !u32 {
    for (routes.lanes, 0..) |key, i| if (json.eq(key, name)) return @intCast(i);
    return error.UnknownLane;
}
fn lanes(a: Allocator, routes: Routes, r: Node, key: json.Text) ![]const u32 {
    const names = try r.items(key);
    const result = try a.alloc(u32, names.len);
    for (names, result) |name, *index| index.* = try lane(routes, try name.string());
    return result;
}
fn changes(a: Allocator, routes: Routes, row: Node) ![]const map.Change {
    const name = try row.value(json.Text, "pathID", "");
    if (name.len == 0) return &.{};
    var list: std.ArrayList(map.Change) = .empty;
    for (routes.point_ids, 0..) |ids, i| for (ids, 0..) |key, j| if (json.eq(key, name)) {
        try list.append(a, .{ .path = @intCast(i), .point = @intCast(j) });
    };
    if (list.items.len == 0) return error.InvalidPathMutation;
    return list.items;
}

pub fn load(a: Allocator, script: Node, scene: terrain.Scene, rules: []const terrain.SiteRule, routes: Routes, b: *@import("attacks.zig").Builder) !map.Spec {
    if (!script.exists()) return .{};
    if (scene.zones.len > 16384) return error.InvalidMap;
    const index = try a.alloc(u32, scene.zones.len);
    const all = try a.alloc(map.Region, scene.zones.len);
    var buffed = false;
    var targeting = false;
    for (scene.zones, all, 0..) |z, *v, i| {
        if (z.source >= index.len) return error.InvalidMapReference;
        index[z.source] = @intCast(i);
        v.* = .{ .area = z.area, .enabled = z.enabled, .wall = z.wall, .circles = z.circles };
        if (z.rule.has("buff")) {
            v.buff = try z.rule.get("buff").decode(a, map.Buff);
            buffed = true;
        }
    }
    const raw_shots = try script.items("shots");
    const Shot = @import("../catalog/types/map_features.zig").Fire.Spec;
    const shots = try a.alloc(Shot, raw_shots.len);
    for (raw_shots, shots) |r, *q| q.* = try r.record(a, Shot, .{ .attack = try b.register(try r.need("attack"), .payload) });
    const raw_motion = try script.items("motions");
    const Motion = @import("../catalog/types/map_features.zig").Motion.Spec;
    const motions = try a.alloc(Motion, raw_motion.len);
    for (raw_motion, motions) |r, *q| q.* = try r.record(a, Motion, .{ .regions = try regions(a, r, index) });
    const raw_obstacles = try script.items("obstacles");
    const objects = try a.alloc(map.Obstacle, raw_obstacles.len);
    for (raw_obstacles, objects) |row, *v| {
        v.* = try row.record(a, map.Obstacle, .{ .regions = try regions(a, row, index), .changes = try changes(a, routes, row) });
        if (!v.destroy) for (v.regions) |i| {
            all[i].replacement = try terrain.surface(try row.str("replacement"), scene.zones[i].rule, rules);
        };
    }
    const controls: []const @import("../catalog/types/map_features.zig").Controls.Control = if (script.has("controls")) try script.get("controls").decode(a, []const @import("../catalog/types/map_features.zig").Controls.Control) else &.{};
    const raw_gizmos = try script.items("gizmos");
    const Gizmo = @import("../catalog/types/map_features.zig").Gizmos.Spec;
    const gizmos = try a.alloc(Gizmo, raw_gizmos.len);
    for (raw_gizmos, gizmos) |r, *q| q.* = try r.record(a, Gizmo, .{
        .control = try target(controls, try r.read(i64, "id")),
        .enabled = try lanes(a, routes, r, "enabled"),
        .disabled = try lanes(a, routes, r, "disabled"),
    });
    const freeze = if (script.get("freeze").exists()) try script.get("freeze").decode(a, map.Freeze) else null;
    const raw_events = try script.items("events");
    const list = try a.alloc(events.Event, raw_events.len);
    for (raw_events, list, 0..) |row, *v, event| {
        const raw = try row.items("triggers");
        const triggers = try a.alloc(events.Trigger, raw.len);
        for (triggers, raw) |*t, r| {
            t.* = try r.record(a, events.Trigger, .{});
            if (t.kind == .pops) t.object = @intCast(event);
            if (t.area) |i| t.area = try remap(index, i);
        }
        v.* = try row.record(a, events.Event, .{ .steps = &.{}, .triggers = triggers });
    }
    for (raw_events, list) |row, *v| {
        const steps = try row.items("steps");
        const compiled = try a.alloc(events.Step, steps.len);
        for (steps, compiled) |r, *q| {
            q.* = try r.record(a, events.Step, .{ .regions = try regions(a, r, index) });
            q.target = switch (q.kind) {
                .area, .pause => try remap(index, q.target),
                .motion, .fire, .flame, .summon => q.target,
                .path, .ship => try lane(routes, try r.str("path")),
                .zone => blk: {
                    targeting = true;
                    break :blk q.target;
                },
                .cycle => q.target,
                .event, .replace, .reduce => try target(list, q.target),
                .control => try target(controls, q.target),
                .active, .sell => try target(objects, q.target),
            };
        }
        v.steps = compiled;
    }
    return .{ .regions = all, .order = index, .obstacles = objects, .events = list, .controls = controls, .freeze = freeze, .buffed = buffed, .targeting = targeting, .motions = motions, .shots = shots, .gizmos = gizmos, .power = try @import("map_towers.zig").load(b, script.get("power"), index), .speed = try script.value(f32, "speed", 1) };
}
