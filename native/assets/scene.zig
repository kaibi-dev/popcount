//! Convert the active Map subtree in Unity hierarchy order. Keep object IDs
//! available for scene actions that refer back to areas and paths.
const std = @import("std");
const src = @import("source.zig");
const data = @import("data.zig");
const spline = @import("spline.zig");
const out = @import("output.zig");
const track = @import("../core/track.zig");
const routes = @import("../ingest/routes.zig");
const Vec = track.Vec;
const XYZ = spline.XYZ;
const Point = spline.Point;
const Node = out.Node;
const Text = src.Text;
const Allocator = std.mem.Allocator;
const eq = src.eq;
const id = data.id;
const flag = data.truth;

pub const area_types = [_]Text{ "track", "water", "land", "unplaceable", "ice", "removable", "waterMermonkey", "shallowWater" };
const passive = [_]Text{ "Map", "BaseArea", "Area", "Path", "PolyLineNodes", "CurvedLineNodes", "BezierLineNodes", "PathSpawner", "AlternateBloonSplitter", "AlternateRoundSplitter", "BloonTagOnlySplitter", "PathPointInfo", "ScrollTexture", "ScrollTextureChangeAction", "AnimatorRandomStartFrame", "PlayAnimationAction", "PlaySoundUnityAction", "PlayMusicUnityAction", "PlayEffectAction", "AdjustShaderAction", "EnableGameObjectAction", "MapProp" };

fn member(list: []const Text, item: Text) bool {
    for (list) |key| if (eq(key, item)) return true;
    return false;
}
fn xyz(p: Node) !XYZ {
    return .{ try p.read(f32, "x"), try p.read(f32, "y"), try p.read(f32, "z") };
}
fn local(t: Node, p: ?XYZ) !XYZ {
    const pos = try xyz(t.get("m_LocalPosition"));
    const q = p orelse return pos;
    const sx, const sy, const sz = try xyz(t.get("m_LocalScale"));
    var x = sx * q[0];
    var y = sy * q[1];
    var z = sz * q[2];
    const rot = t.get("m_LocalRotation");
    const a, const b, const c = try xyz(rot);
    if (a != 0 or b != 0 or c != 0) {
        const w = try rot.read(f32, "w");
        const u = 2 * (b * z - c * y);
        const v = 2 * (c * x - a * z);
        const r = 2 * (a * y - b * x);
        x = (x + w * u) + (b * r - c * v);
        y = (y + w * v) + (c * u - a * r);
        z = (z + w * r) + (a * v - b * u);
    }
    return .{ pos[0] + x, pos[1] + y, pos[2] + z };
}

pub fn project(p: XYZ) Vec {
    return .{ .x = p[0], .y = -p[2] - p[1] / track.camera };
}

pub fn csv(a: Allocator, raw: Text) ![]const Text {
    var list: std.ArrayList(Text) = .empty;
    var it = std.mem.splitScalar(u8, raw, ',');
    while (it.next()) |part| {
        const v = src.trim(part);
        if (v.len != 0 and !eq(v, "{empty}")) try list.append(a, v);
    }
    return list.items;
}

const Lane = struct {
    previous: Node,
    next: Node,
    spawn_mark: ?u32,
    leak_mark: ?u32,
    key: i64,
    name: Text,
    active: bool,
    hidden: bool,
    points: []Vec,
    heights: []f32,
    effects: []spline.Effect,
    length: f32,

    fn geometry(l: Lane, a: Allocator) !Node {
        const end = Vec{ .x = -1000, .y = -1000 };
        return out.node(a, .{ .name = try std.fmt.allocPrint(a, "PathModel_{s}", .{l.name}), .pathId = l.name, .isActive = l.active, .isHidden = l.hidden, .length = l.length, .hasBloons = false, .hasMoabs = false, .onlyHasCamo = true, .spawn = if (l.spawn_mark) |i| l.points[i] else end, .leak = if (l.leak_mark) |i| l.points[i] else end, .points = l.points });
    }

    pub fn route(l: Lane, a: Allocator) !Node {
        const limits = try routes.dimensionsAt(a, l.points, l.heights, l.spawn_mark, l.leak_mark);
        var lane = try out.node(a, .{ .pathId = l.name, .isActive = l.active, .isHidden = l.hidden, .length = limits[0], .spawnDist = limits[1], .leakDist = limits[2], .entrance = l.previous.nonempty(), .exit = l.next.nonempty(), .rebuild = true });
        if (l.spawn_mark) |i| try out.put(a, &lane, "spawnMark", i);
        if (l.leak_mark) |i| try out.put(a, &lane, "leakMark", i);
        if (l.previous.nonempty()) try out.put(a, &lane, "previous", l.previous);
        if (l.next.nonempty()) try out.put(a, &lane, "next", l.next);
        if (l.heights.len != 0) try out.put(a, &lane, "heights", l.heights);
        if (l.effects.len != 0) try out.put(a, &lane, "effects", l.effects);
        return lane;
    }
};

pub const Map = struct {
    a: Allocator,
    scene: *const data.Scene,
    name: Text,
    rows: std.ArrayList(i64) = .empty,
    issues: std.ArrayList(Text) = .empty,
    areas: Node,
    area_index: std.AutoHashMapUnmanaged(i64, u32) = .empty,
    terrain: Node,
    blockers: Node,
    lanes: std.ArrayList(Lane) = .empty,
    split: Node = .{},
    authored_split: Node = .{},
    script: Node = .{},
    obstacles: Node,
    controls: Node,
    gizmos: Node,
    speed: f32 = 1,
    shots: Node,
    motions: Node,

    pub fn load(a: Allocator, scene: *const data.Scene, name: Text, reverse: bool) !Map {
        var m = Map{ .a = a, .scene = scene, .name = name, .areas = out.array(a), .blockers = out.array(a), .terrain = out.array(a), .obstacles = out.array(a), .controls = out.array(a), .motions = out.array(a), .shots = out.array(a), .gizmos = out.array(a) };
        try m.walk(try m.transform(scene.root), 0);
        try m.buildAreas();
        for (m.rows.items) |k| {
            if (eq(scene.kind(k), "Path")) try m.lanes.append(a, try m.path(k, reverse));
        }
        if (m.lanes.items.len == 0) try m.issue("Missing paths");
        m.split = try @import("routing.zig").split(&m, try m.first("PathSpawner"), reverse);
        m.script = try @import("map_actions.zig").compile(&m);
        return m;
    }

    pub fn issue(m: *Map, text: Text) !void {
        if (!member(m.issues.items, text)) try m.issues.append(m.a, text);
    }
    pub fn gameObject(m: *const Map, key: i64) !Node {
        const row = try m.scene.get(key);
        if (row.has("m_GameObject")) return m.scene.get(try id(row.get("m_GameObject")));
        return row;
    }
    pub fn objectName(m: *const Map, key: i64) !Text {
        return (try m.gameObject(key)).str("m_Name");
    }
    pub fn transform(m: *const Map, key: i64) !i64 {
        const row = try m.gameObject(key);
        return id((try row.get("m_Component").at(0)).get("component"));
    }
    fn enabled(m: *const Map, key: i64) !bool {
        if (m.scene.kind(key).len == 0) return false;
        const r = try m.scene.get(key);
        return !r.has("m_Enabled") or try flag(r, "m_Enabled");
    }
    fn walk(m: *Map, key: i64, depth: u16) !void {
        if (depth > 256 or m.rows.items.len > m.scene.objects.count()) return error.InvalidHierarchy;
        const obj = try m.gameObject(key);
        if (!try flag(obj, "m_IsActive")) return;
        for (try obj.items("m_Component")) |entry| {
            const k = try id(entry.get("component"));
            const class = m.scene.kind(k);
            // Path components belong to active GameObjects. A disabled
            // Path and curve can still be referenced by the splitter.
            if (!eq(class, "Path") and !try m.enabled(k)) continue;
            try m.rows.append(m.a, k);
            if (!member(&passive, class) and !@import("map_actions.zig").handles(class)) try m.issue(class);
        }
        for (try (try m.scene.get(key)).items("m_Children")) |child| try m.walk(try id(child), depth + 1);
    }

    pub fn world(m: *const Map, key: i64, point: ?XYZ) !XYZ {
        var p = point;
        var k = key;
        var depth: usize = 0;
        while (k != 0) : (depth += 1) {
            if (depth > 256) return error.InvalidHierarchy;
            const t = try m.scene.get(k);
            p = try local(t, p);
            k = try id(t.get("m_Father"));
        }
        return p orelse error.MissingTransform;
    }

    fn first(m: *const Map, class: Text) !Node {
        for (m.rows.items) |k| if (eq(m.scene.kind(k), class)) return m.scene.get(k);
        return .{};
    }
    fn areaType(r: Node) !Text {
        const i = try r.value(u32, "type", 2);
        if (i >= area_types.len) return error.UnknownAreaType;
        return area_types[i];
    }
    fn buildAreas(m: *Map) !void {
        const a = m.a;
        try out.add(a, &m.areas, .{ .name = "AreaModel_BaseArea", .type = try areaType(try m.first("BaseArea")), .isBlocker = false, .isDisabled = false, .points = [4][2]i32{ .{ -150, 116 }, .{ 150, 116 }, .{ 150, -116 }, .{ -150, -116 } }, .holes = null });
        const empty = out.array(a);
        try out.add(a, &m.terrain, .{ .height = 0, .sizes = empty, .sets = empty, .exclude = empty, .blockerCount = 0 });
        for (m.rows.items) |key| {
            if (!eq(m.scene.kind(key), "Area")) continue;
            const r = try m.scene.get(key);
            const t = try m.transform(key);
            const polygons = try r.items("polygons");
            if (polygons.len == 0) {
                try m.issue("Missing area polygons");
                continue;
            }
            const rings = try a.alloc([]const Vec, polygons.len);
            for (polygons, rings) |poly, *ring| {
                const coords = try poly.items("points");
                const points = try a.alloc(Vec, coords.len);
                for (points, coords) |*v, p| v.* = project(try m.world(t, try xyz(p)));
                ring.* = points;
            }
            const disabled = try flag(r, "isDisabled");
            const holes: ?[]const []const Vec = if (rings.len > 1) rings[1..] else null;
            try m.area_index.put(a, key, @intCast((try m.areas.list()).len));
            try out.add(a, &m.areas, .{ .name = try std.fmt.allocPrint(a, "AreaModel_{s}", .{try m.objectName(key)}), .type = try areaType(r), .isBlocker = try flag(r, "isBlocker"), .isDisabled = disabled, .points = rings[0], .holes = holes });
            const circles = try r.items("blockerCircles");
            try out.add(a, &m.terrain, .{ .height = (try m.world(t, null))[1], .sizes = try csv(a, try r.value(Text, "filterInTowerSizes", "")), .sets = try csv(a, try r.value(Text, "filterInTowerSets", "")), .exclude = try csv(a, try r.value(Text, "filterOutSpecificTowers", "")), .blockerCount = if (disabled) 0 else circles.len });
            if (r.get("buffs").nonempty()) {
                const last = &m.terrain.v.array.items[m.terrain.v.array.items.len - 1];
                const buff = try @import("map_actions.zig").buffs(m, r);
                try last.object.put(a, "buff", buff.v);
            }
            if (disabled and circles.len > 0) {
                var circles_out = out.array(a);
                for (circles) |c| {
                    const pos = c.get("position");
                    try out.add(a, &circles_out, [4]f32{ try pos.read(f32, "x"), try pos.read(f32, "y"), (try m.world(t, null))[1], try c.read(f32, "radius") });
                }
                const last = &m.terrain.v.array.items[m.terrain.v.array.items.len - 1];
                try last.object.put(a, "storedBlockers", circles_out.v);
            }
            if (!disabled) for (circles) |c| {
                const pos = c.get("position");
                try out.add(a, &m.blockers, .{ .x = try pos.read(f32, "x"), .y = try pos.read(f32, "y"), .radius = try c.read(f32, "radius") });
            };
        }
    }

    pub fn nodes(m: *Map, key: i64, depth: u16) ![]const Point {
        return m.line(key, depth, false);
    }

    fn line(m: *Map, key: i64, depth: u16, referenced: bool) ![]const Point {
        if (depth > 256) return error.InvalidHierarchy;
        var effect = spline.Effect{};
        for (try (try m.gameObject(key)).items("m_Component")) |entry| {
            const k = try id(entry.get("component"));
            const kind = m.scene.kind(k);
            if (!try m.enabled(k) and !(referenced and (eq(kind, "PolyLineNodes") or eq(kind, "CurvedLineNodes") or eq(kind, "BezierLineNodes")))) continue;
            const r = try m.scene.get(k);
            if (eq(kind, "PathPointInfo")) effect = .{
                .id = try r.value(Text, "id", ""),
                .scale = try r.read(f32, "bloonScale"),
                .moab_scale = try r.read(f32, "moabScale"),
                .immune = try flag(r, "bloonsInvulnerable"),
                .moab_immune = try flag(r, "moabsInvulnerable"),
                .speed = try r.read(f32, "bloonSpeedMultiplier"),
                .no_target = try flag(r, "disablePathTargeting"),
            };
            if (!eq(kind, "PolyLineNodes") and !eq(kind, "CurvedLineNodes") and !eq(kind, "BezierLineNodes")) continue;
            var children: std.ArrayList(Point) = .empty;
            for (try (try m.scene.get(key)).items("m_Children")) |child| {
                const more = try m.line(try id(child), depth + 1, false);
                if (children.items.len + more.len > 100000) return error.InvalidRoute;
                try children.appendSlice(m.a, more);
            }
            if (try flag(r, "close")) try m.issue("Closed path");
            if (eq(kind, "CurvedLineNodes")) return spline.curve(m.a, children.items, try r.read(u32, "samplesPer100Units"));
            if (eq(kind, "BezierLineNodes")) return spline.bezier(m.a, children.items);
            return children.items;
        }
        const leaf = try m.a.alloc(Point, 1);
        leaf[0] = .{ .xyz = try m.world(key, null), .effect = effect };
        return leaf;
    }

    // Path.get_Def (1818080) resolves the line on the GameObject
    // directly, including ShipCapture's disabled BossPath curve.
    fn path(m: *Map, key: i64, reverse: bool) !Lane {
        const r = try m.scene.get(key);
        const links = @import("routing.zig");
        const previous = try links.edges(m, try id(r.get(if (reverse) "exitSplitter" else "entrySplitter")));
        const next = try links.edges(m, try id(r.get(if (reverse) "entrySplitter" else "exitSplitter")));
        const root = try m.transform(key);
        var marker: ?XYZ = null;
        for (m.rows.items) |row| if (eq(m.scene.kind(row), "LeakPoint") and try @import("map_actions.zig").beneath(m, row, root)) {
            marker = try m.world(try m.transform(row), null);
            break;
        };
        var mark: ?u32 = null;
        const marks = try m.line(root, 0, !try m.enabled(key));
        const points = try m.a.alloc(Vec, marks.len);
        const heights = try m.a.alloc(f32, marks.len);
        const effects = try m.a.alloc(spline.Effect, marks.len);
        var elevated = false;
        var buffed = false;
        for (marks, 0..) |p, i| {
            const j = if (reverse) marks.len - 1 - i else i;
            points[j] = project(p.xyz);
            if (marker) |xyz_marker| if (std.mem.eql(f32, &xyz_marker, &p.xyz)) {
                mark = @intCast(j);
            };
            heights[j] = p.xyz[1];
            effects[j] = p.effect;
            elevated = elevated or heights[j] != 0;
            buffed = buffed or !p.effect.empty();
        }
        const distances = try routes.distances(m.a, points, heights, &.{});
        return .{ .key = key, .previous = previous, .next = next, .spawn_mark = if (reverse) mark else null, .leak_mark = if (reverse) null else mark, .name = try m.objectName(key), .active = try flag(r, "isActive"), .hidden = try flag(r, "isHidden"), .points = points, .length = distances[distances.len - 1], .heights = heights[0..if (elevated) heights.len else 0], .effects = effects[0..if (buffed) effects.len else 0] };
    }

    pub fn geometry(m: *const Map, restrictions: Node) !Node {
        var paths = out.array(m.a);
        for (m.lanes.items) |l| try out.add(m.a, &paths, try l.geometry(m.a));
        return out.node(m.a, .{ .map = m.name, .areas = m.areas, .paths = paths, .blockers = m.blockers, .obstacles = m.obstacles, .gizmos = m.controls, .zones = null, .validZones = null, .restrictions = restrictions });
    }

    pub fn routing(m: *const Map) !Node {
        return @import("routing.zig").routing(m);
    }
};
