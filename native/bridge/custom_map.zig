//! Offline BTD6 Map Editor / Maplist custom map importer.
//! Converts decoded Ninja Kiwi CustomMapModel JSON + a donor .pcat catalog
//! into a standalone playable PCAT 117 catalog with zero game launch required.
const std = @import("std");
const common = @import("common.zig");
const Text = common.Text;
const Node = common.Node;
const out = common.out;
const Allocator = std.mem.Allocator;
const archive = @import("../catalog/archive.zig");
const graph = @import("../catalog/catalog.zig");
const track = @import("../core/track.zig");
const place = @import("../maps/placement.zig");
const terrain = @import("../ingest/terrain.zig");
const routes = @import("../ingest/routes.zig");
const grid_types = @import("../catalog/types/grid.zig");
const sim = @import("../sim/match.zig");
const model = @import("../catalog/model.zig");
const Vec = track.Vec;

const area_types = [_]Text{ "track", "water", "land", "unplaceable", "ice", "removable", "waterMermonkey", "shallowWater" };

const EditorNode = struct {
    pos: Vec,
    left: Vec,
    right: Vec,
    invul_bloons: bool = false,
    invul_moabs: bool = false,
    scale_bloons: f32 = 1,
    scale_moabs: f32 = 1,
    speed_scale: f32 = 1,
};

fn parseVec(n: Node) !Vec {
    switch (n.v) {
        .string => |s| {
            var it = std.mem.splitScalar(u8, s, ',');
            const xs = std.mem.trim(u8, it.next() orelse return error.InvalidVector, " \t\r\n");
            const ys = std.mem.trim(u8, it.next() orelse return error.InvalidVector, " \t\r\n");
            return .{
                .x = try std.fmt.parseFloat(f32, xs),
                .y = try std.fmt.parseFloat(f32, ys),
            };
        },
        .object => return .{
            .x = try n.value(f32, "x", 0),
            .y = try n.value(f32, "y", 0),
        },
        .array => |arr| {
            if (arr.items.len < 2) return error.InvalidVector;
            return .{
                .x = try (try n.at(0)).number(f32),
                .y = try (try n.at(1)).number(f32),
            };
        },
        else => return .{},
    }
}

fn parseEditorNodes(a: Allocator, list: []const Node) ![]const EditorNode {
    const res = try a.alloc(EditorNode, list.len);
    for (list, res) |row, *dst| {
        dst.* = .{
            .pos = try parseVec(row.get("position")),
            .left = if (row.has("leftTangent")) try parseVec(row.get("leftTangent")) else .{},
            .right = if (row.has("rightTangent")) try parseVec(row.get("rightTangent")) else .{},
            .invul_bloons = try row.flag("invulBloons"),
            .invul_moabs = try row.flag("invulMoabs"),
            .scale_bloons = try row.value(f32, "scaleBloonsState", 1),
            .scale_moabs = try row.value(f32, "scaleMoabsState", 1),
            .speed_scale = try row.value(f32, "speedScaleState", 1),
        };
    }
    return res;
}

fn cubic(p0: Vec, c1: Vec, c2: Vec, p1: Vec, t: f32) Vec {
    const u = 1.0 - t;
    const uu = u * u;
    const tt = t * t;
    const w0 = uu * u;
    const w1 = 3.0 * uu * t;
    const w2 = 3.0 * u * tt;
    const w3 = tt * t;
    return .{
        .x = w0 * p0.x + w1 * c1.x + w2 * c2.x + w3 * p1.x,
        .y = w0 * p0.y + w1 * c1.y + w2 * c2.y + w3 * p1.y,
    };
}

fn dist(a: Vec, b: Vec) f32 {
    return @sqrt(a.sub(b).len2());
}

// Build 27219645 SplineUtils.CalculateEvenlySpacedPoints (0x1458DA0).
// resolution = 0.5, path spacing = 0.5, closed-area spacing = 2.0.
fn sampleSpline(a: Allocator, nodes: []const EditorNode, closed: bool, sharp: bool, spacing: f32) ![]const Vec {
    if (nodes.len < 2) return error.InvalidRoute;
    var pts: std.ArrayList(Vec) = .empty;
    const segs = if (closed) nodes.len else nodes.len - 1;
    var prev = nodes[0].pos;
    try pts.append(a, prev);
    var carry: f32 = 0;

    for (0..segs) |i| {
        const n0 = nodes[i];
        const n1 = nodes[(i + 1) % nodes.len];
        const p0 = n0.pos;
        const p1 = n1.pos;
        const c1 = if (sharp) p0 else p0.add(n0.right);
        const c2 = if (sharp) p1 else p1.add(n1.left);
        const chord = dist(p0, p1);
        const ctrl = dist(p0, c1) + dist(c1, c2) + dist(c2, p1);
        const est = chord + 0.5 * ctrl;
        const raw_divs = @as(usize, @intFromFloat(@ceil(est * 0.5 * 10.0)));
        const divs = @max(@as(usize, 1), @min(raw_divs, 2000));
        var s: usize = 1;
        while (s <= divs) : (s += 1) {
            const t = @as(f32, @floatFromInt(s)) / @as(f32, @floatFromInt(divs));
            const cur = if (sharp)
                Vec{ .x = p0.x + (p1.x - p0.x) * t, .y = p0.y + (p1.y - p0.y) * t }
            else
                cubic(p0, c1, c2, p1, t);
            const d = dist(prev, cur);
            if (d <= 1e-6) continue;
            carry += d;
            while (carry >= spacing) {
                const overshoot = carry - spacing;
                const frac = std.math.clamp(1.0 - overshoot / d, 0.0, 1.0);
                const emitted = Vec{
                    .x = prev.x + (cur.x - prev.x) * frac,
                    .y = prev.y + (cur.y - prev.y) * frac,
                };
                if (pts.items.len == 0 or dist(pts.items[pts.items.len - 1], emitted) > 1e-3) {
                    try pts.append(a, emitted);
                }
                carry = overshoot;
            }
            prev = cur;
        }
    }
    if (!closed) {
        const last = nodes[nodes.len - 1].pos;
        if (dist(pts.items[pts.items.len - 1], last) > 1e-3) try pts.append(a, last);
    } else if (pts.items.len >= 3 and dist(pts.items[0], pts.items[pts.items.len - 1]) < spacing * 0.5) {
        _ = pts.pop();
    }
    return pts.items;
}

// Build a clean closed ribbon polygon around a custom path so placement validation
// and the viewer render the exact custom track width (2 * pathWidth).
fn trackRibbon(a: Allocator, path_pts: []const Vec, half_width: f32) ![]const Vec {
    var thinned: std.ArrayList(Vec) = .empty;
    for (path_pts, 0..) |p, i| {
        if (i == 0 or i + 1 == path_pts.len or dist(thinned.items[thinned.items.len - 1], p) >= 4.0) {
            try thinned.append(a, p);
        }
    }
    const n = thinned.items.len;
    if (n < 2) return error.InvalidRoute;
    var left = try a.alloc(Vec, n);
    var right = try a.alloc(Vec, n);
    for (0..n) |i| {
        const p_prev = thinned.items[if (i == 0) 0 else i - 1];
        const p_next = thinned.items[if (i + 1 == n) n - 1 else i + 1];
        var dx = p_next.x - p_prev.x;
        var dy = p_next.y - p_prev.y;
        const len = @sqrt(dx * dx + dy * dy);
        if (len > 1e-5) {
            dx /= len;
            dy /= len;
        } else {
            dx = 1;
            dy = 0;
        }
        const nx = -dy * half_width;
        const ny = dx * half_width;
        left[i] = .{ .x = thinned.items[i].x + nx, .y = thinned.items[i].y + ny };
        right[i] = .{ .x = thinned.items[i].x - nx, .y = thinned.items[i].y - ny };
    }
    var poly: std.ArrayList(Vec) = .empty;
    try poly.ensureTotalCapacity(a, n * 2);
    for (left) |p| poly.appendAssumeCapacity(p);
    var j: usize = n;
    while (j > 0) {
        j -= 1;
        poly.appendAssumeCapacity(right[j]);
    }
    return poly.items;
}

fn defaultBaseTerrain(texture_id: i64) Text {
    // Common water base textures in BTD6 Map Editor (open ocean / pond / flood).
    return switch (texture_id) {
        50004, 50011, 50014 => "water",
        else => "land",
    };
}

fn remapSurfaces(a: Allocator, old: []const place.Surface, zones: anytype) ![]const place.Surface {
    var land_types: u64 = 0;
    var land_allowed: u64 = 0;
    var water_types: u64 = 0;
    var water_allowed: u64 = 0;
    var shallow_types: u64 = 0;
    var shallow_allowed: u64 = 0;
    for (old) |s| {
        if (s.land) {
            land_types |= s.types;
            land_allowed |= s.allowed;
        }
        if (s.water) {
            water_types |= s.types;
            water_allowed |= s.allowed;
        }
        if (s.shallow) {
            shallow_types |= s.types;
            shallow_allowed |= s.allowed;
        }
    }
    if (shallow_types == 0 and water_types != 0) {
        shallow_types = water_types;
        shallow_allowed = water_allowed;
    }
    const out_s = try a.alloc(place.Surface, zones.len);
    for (zones, out_s) |z, *dst| {
        const is_land = common.eq(z.kind, "land");
        const is_water = common.eq(z.kind, "water");
        const is_shallow = common.eq(z.kind, "shallowWater") or common.eq(z.kind, "waterMermonkey");
        dst.* = .{
            .types = if (is_land) land_types else if (is_water) water_types else if (is_shallow) shallow_types else 0,
            .allowed = if (is_land) land_allowed else if (is_water) water_allowed else if (is_shallow) shallow_allowed else 0,
            .land = is_land,
            .water = is_water,
            .shallow = is_shallow,
        };
    }
    return out_s;
}

fn remapSubtower(a: Allocator, spec: @import("../catalog/types/deployments.zig").Subtower.Spec, zones: anytype) !@import("../catalog/types/deployments.zig").Subtower.Spec {
    var copy = spec;
    if (copy.landing) |*land| {
        land.surfaces = try remapSurfaces(a, land.surfaces, zones);
    }
    return copy;
}

pub fn run(c: common.Context, args: []const Text) !void {
    var it = common.Args{ .list = args };
    const base_path = try it.value();
    const custom_path = try it.value();
    const out_path = try it.value();
    var code_override: ?Text = null;
    var name_override: ?Text = null;
    var base_override: ?Text = null;
    while (it.next()) |arg| {
        if (common.eq(arg, "--code")) {
            code_override = try it.value();
        } else if (common.eq(arg, "--name")) {
            name_override = try it.value();
        } else if (common.eq(arg, "--base-terrain")) {
            base_override = try it.value();
        } else return error.InvalidArguments;
    }

    if (try c.exists(common.cwd(), out_path)) return error.PathAlreadyExists;
    if (std.fs.path.dirname(out_path)) |parent| {
        if (!try c.exists(common.cwd(), parent)) try common.cwd().createDirPath(c.io, parent);
    }

    const a = c.a;
    // 1. Open donor .pcat catalog and metadata
    const base_bytes = try common.cwd().readFileAlloc(c.io, base_path, std.heap.page_allocator, .limited(512 * 1024 * 1024));
    defer std.heap.page_allocator.free(base_bytes);
    var raw_meta: Text = undefined;
    const base_cat = try archive.openWithMetadata(base_bytes, &raw_meta);
    defer base_cat.release();
    const base_info = try Node.parse(a, raw_meta);

    // 2. Parse decoded CustomMapModel JSON
    const custom_doc = try c.file(custom_path);
    const cm = if (custom_doc.has("customMapModel")) custom_doc.get("customMapModel") else custom_doc;
    const map_name = name_override orelse try custom_doc.value(Text, "name", "CustomMap");
    const custom_code = code_override orelse try custom_doc.value(Text, "id", "");
    const base_tex = try cm.value(i64, "baseMapTextureId", 50000);
    const base_kind = base_override orelse defaultBaseTerrain(base_tex);

    // 3. Build areas & terrain JSON (BaseArea + track ribbons + Editor AreaData)
    var areas_json = out.array(a);
    var terrain_json = out.array(a);
    const empty_arr = out.array(a);

    try out.add(a, &areas_json, .{
        .name = "AreaModel_BaseArea",
        .type = base_kind,
        .isBlocker = false,
        .isDisabled = false,
        .points = [4][2]f32{ .{ -150, 116 }, .{ 150, 116 }, .{ 150, -116 }, .{ -150, -116 } },
        .holes = null,
    });
    try out.add(a, &terrain_json, .{
        .height = @as(f32, 0),
        .sizes = empty_arr,
        .sets = empty_arr,
        .exclude = empty_arr,
        .blockerCount = @as(u32, 0),
    });

    // 4. Sample PathData + build track ribbons & routing spec
    const path_rows = try cm.items("PathData");
    if (path_rows.len == 0) return error.InvalidRoute;
    var geo_paths = out.array(a);
    var route_defs = try a.alloc(Node, path_rows.len);
    var seqs = try a.alloc([]const bool, path_rows.len);
    var max_seq: usize = 0;

    for (path_rows, 0..) |prow, idx| {
        const nodes = try parseEditorNodes(a, try prow.items("nodes"));
        const sharp = try prow.flag("sharpCorners");
        const sampled = try sampleSpline(a, nodes, false, sharp, 0.5);
        const dims = try routes.dimensionsAt(a, sampled, &.{}, null, null);
        const path_id = try std.fmt.allocPrint(a, "EditorPath{d}", .{idx + 1});
        const path_name = try std.fmt.allocPrint(a, "PathModel_{s}", .{path_id});

        var pts_json = out.array(a);
        for (sampled) |p| try out.add(a, &pts_json, [2]f32{ p.x, p.y });
        try out.add(a, &geo_paths, .{
            .name = path_name,
            .pathId = path_id,
            .isActive = true,
            .isHidden = false,
            .length = dims[0],
            .hasBloons = false,
            .hasMoabs = false,
            .onlyHasCamo = true,
            .spawn = sampled[0],
            .leak = sampled[sampled.len - 1],
            .points = pts_json,
        });
        route_defs[idx] = try out.node(a, .{
            .pathId = path_id,
            .isActive = true,
            .isHidden = false,
            .length = dims[0],
            .spawnDist = dims[1],
            .leakDist = dims[2],
            .entrance = false,
            .exit = false,
            .rebuild = true,
        });

        // Track placement ribbon (Map.IsPointOnCustomPath: 2 * pathWidth)
        const pw = try prow.value(f32, "pathWidth", 2.0);
        const half_w = @max(@as(f32, 4.5), pw * 2.0);
        const ribbon = try trackRibbon(a, sampled, half_w);
        var rib_json = out.array(a);
        for (ribbon) |p| try out.add(a, &rib_json, [2]f32{ p.x, p.y });
        try out.add(a, &areas_json, .{
            .name = try std.fmt.allocPrint(a, "AreaModel_CustomTrack_{d}", .{idx + 1}),
            .type = "track",
            .isBlocker = false,
            .isDisabled = false,
            .points = rib_json,
            .holes = null,
        });
        try out.add(a, &terrain_json, .{
            .height = @as(f32, 50.0),
            .sizes = empty_arr,
            .sets = empty_arr,
            .exclude = empty_arr,
            .blockerCount = @as(u32, 0),
        });

        const seq_nodes = try prow.items("pathEnabledSequence");
        const flags = try a.alloc(bool, seq_nodes.len);
        for (seq_nodes, flags) |sn, *f| f.* = sn.v == .bool and sn.v.bool;
        seqs[idx] = flags;
        if (flags.len > max_seq) max_seq = flags.len;
    }

    // 5. Sample Editor AreaData
    const area_rows = try cm.items("AreaData");
    for (area_rows, 0..) |arow, idx| {
        const raw_nodes = try arow.items("nodes");
        if (raw_nodes.len < 3) continue;
        const nodes = try parseEditorNodes(a, raw_nodes);
        const sharp = try arow.flag("sharpCorners");
        const sampled = try sampleSpline(a, nodes, true, sharp, 2.0);
        if (sampled.len < 3) continue;
        const area_obj = arow.get("area");
        const atype_idx = try area_obj.value(u32, "areaType", 2);
        const atype = if (atype_idx < area_types.len) area_types[atype_idx] else "unplaceable";
        const blk_only = try area_obj.flag("isTowerPlacementBlockingOnly");
        const is_blocker = atype_idx == 3 and !blk_only;
        const layer = try arow.value(i32, "layer", 1);
        // Build 27219645: sight-blocking unplaceable = 100, other areas = layer / 100.
        const height: f32 = if (is_blocker) 100.0 else @as(f32, @floatFromInt(layer)) / 100.0;

        var poly_json = out.array(a);
        for (sampled) |p| try out.add(a, &poly_json, [2]f32{ p.x, p.y });
        try out.add(a, &areas_json, .{
            .name = try std.fmt.allocPrint(a, "AreaModel_Custom_{d}", .{idx}),
            .type = atype,
            .isBlocker = is_blocker,
            .isDisabled = false,
            .placementOnly = blk_only,
            .points = poly_json,
            .holes = null,
        });
        try out.add(a, &terrain_json, .{
            .height = height,
            .sizes = empty_arr,
            .sets = empty_arr,
            .exclude = empty_arr,
            .blockerCount = @as(u32, 0),
        });
    }

    // 6. Build routing splitter (AlternateRoundMultiPath from pathEnabledSequence)
    var routing_paths = out.array(a);
    var groups = out.array(a);
    var use_multi = false;
    const total_seqs = blk: {
        const settings = cm.get("MapEditorSettingsData");
        const configured = if (settings.exists()) try settings.value(usize, "totalPathPatternSequences", max_seq) else max_seq;
        break :blk if (configured > 0) @min(configured, max_seq) else max_seq;
    };
    if (path_rows.len > 1 and total_seqs > 0) {
        for (0..total_seqs) |s| {
            var count: u32 = 0;
            for (0..path_rows.len) |pi| {
                const enabled = if (s < seqs[pi].len) seqs[pi][s] else true;
                if (enabled) {
                    try out.add(a, &routing_paths, route_defs[pi]);
                    count += 1;
                }
            }
            if (count == 0) {
                for (route_defs) |rd| try out.add(a, &routing_paths, rd);
                count = @intCast(route_defs.len);
            }
            if (count != path_rows.len) use_multi = true;
            try out.add(a, &groups, count);
        }
    }
    var routing_spec = out.object();
    if (use_multi) {
        try out.extend(a, &routing_spec, .{
            .type = "AlternateRoundMultiPath",
            .paths = routing_paths,
            .groups = groups,
        });
    } else {
        var flat = out.array(a);
        for (route_defs) |rd| try out.add(a, &flat, rd);
        try out.extend(a, &routing_spec, .{
            .type = "AlternateBloons",
            .paths = flat,
        });
    }

    // 7. Build geometry node & compile terrain + routes via the engine's own ingest modules!
    const geometry = try out.node(a, .{
        .map = map_name,
        .areas = areas_json,
        .paths = geo_paths,
        .blockers = empty_arr,
        .obstacles = empty_arr,
        .gizmos = empty_arr,
        .zones = null,
        .validZones = null,
        .restrictions = out.object(),
    });
    const scene_terrain = try terrain.load(a, geometry, terrain_json);
    const new_routes = try routes.load(a, geometry, routing_spec);

    // 8. Compute placement surfaces & 237-point placement grid from donor shop rules
    const d_old = &base_cat.data;
    const meta_items = try base_info.items("items");
    const rules = try a.alloc(terrain.SiteRule, d_old.shop.len);
    const shapes = try a.alloc(place.Shape, d_old.shop.len);
    for (d_old.shop, rules, shapes, 0..) |shop_item, *rule, *shape, i| {
        shape.* = shop_item.shape;
        var types_list: std.ArrayList(Text) = .empty;
        if (i < meta_items.len and meta_items[i].has("areas")) {
            for (try meta_items[i].items("areas")) |tn| try types_list.append(a, try tn.string());
        } else {
            if (shop_item.land) try types_list.append(a, "land");
            if (shop_item.water) try types_list.append(a, "water");
        }
        rule.* = .{
            .name = shop_item.name,
            .radius = shop_item.shape.radius,
            .category = shop_item.category,
            .types = types_list.items,
        };
    }
    const new_surfaces = try scene_terrain.surfaces(a, rules);
    const grid_pts = try grid_types.Layout.wide.points(a);
    const mask = try a.alloc(u8, d_old.shop.len * grid_pts.len);
    try place.grid(.{
        .areas = scene_terrain.terrain.areas,
        .surfaces = new_surfaces,
        .shapes = shapes,
        .points = grid_pts,
    }, mask);

    const new_shop = try a.dupe(graph.Shop, d_old.shop);
    var sites_meta = out.object();
    var grid_meta = out.object();
    for (new_shop, 0..) |*shop_item, i| {
        const row = mask[i * grid_pts.len ..][0..grid_pts.len];
        const shop_sites = try a.alloc(place.Site, grid_pts.len);
        var valid_arr = out.array(a);
        var all_arr = out.array(a);
        for (grid_pts, row, shop_sites) |pt, ok, *slot| {
            slot.* = .{ .pos = pt, .valid = ok != 0 };
            try out.add(a, &all_arr, [2]f32{ pt.x, pt.y });
            if (ok != 0) try out.add(a, &valid_arr, [2]f32{ pt.x, pt.y });
        }
        shop_item.sites = shop_sites;
        try out.put(a, &sites_meta, shop_item.name, valid_arr);
        try out.put(a, &grid_meta, shop_item.name, all_arr);
    }

    // 9. Patch Definition (including all terrain-sized surface tables) & Metadata JSON
    var def = d_old.*;
    def.map = map_name;
    def.setup.paths = new_routes.paths;
    def.setup.terrain = scene_terrain.terrain;
    def.setup.centers = new_routes.centers;
    def.lanes = new_routes.lanes;
    def.split = new_routes.split;
    def.path_points = new_routes.points;
    def.surfaces = new_surfaces;
    def.maps = .{};
    def.initial = &.{};
    def.shop = new_shop;

    // Remap attack deployment layouts
    const new_attacks = try a.dupe(model.Attack, d_old.setup.attacks);
    for (new_attacks) |*att| {
        if (att.get(.deployment) != null) {
            const behs = try a.dupe(model.AttackBehavior, att.behaviors);
            for (behs) |*beh| {
                if (beh.* == .deployment) {
                    beh.deployment.surfaces = try remapSurfaces(a, beh.deployment.surfaces, scene_terrain.zones);
                }
            }
            att.setBehaviors(behs);
        }
    }
    def.setup.attacks = new_attacks;

    // Remap profile handler layouts, permanent subtowers, and ability effect surfaces
    const new_profiles = try a.dupe(graph.Profile, d_old.profiles);
    for (new_profiles) |*p| {
        if (p.handler) |*h| {
            for (&h.layouts) |*ml| {
                if (ml.*) |*lay| lay.surfaces = try remapSurfaces(a, lay.surfaces, scene_terrain.zones);
            }
        }
        if (p.permanent) |perm| p.permanent = try remapSubtower(a, perm, scene_terrain.zones);
        if (p.abilities.len > 0) {
            const abs = try a.dupe(@import("../catalog/types/powers.zig").Spec, p.abilities);
            for (abs) |*ab| {
                if (ab.effects.len == 0) continue;
                const effs = try a.dupe(@import("../catalog/types/powers.zig").Effect, ab.effects);
                for (effs) |*ef| {
                    switch (ef.*) {
                        .mine => |*q| q.surfaces = try remapSurfaces(a, q.surfaces, scene_terrain.zones),
                        .summon => |*u| u.* = try remapSubtower(a, u.*, scene_terrain.zones),
                        .sequence => |*seq| {
                            const list = try a.dupe(@import("../catalog/types/deployments.zig").Engineer.Design, seq.towers);
                            for (list) |*des| des.unit = try remapSubtower(a, des.unit, scene_terrain.zones);
                            seq.towers = list;
                        },
                        else => {},
                    }
                }
                ab.effects = effs;
            }
            p.abilities = abs;
        }
    }
    def.profiles = new_profiles;

    // Remap Geraldo shop ground-item surfaces
    if (def.geraldo) |*g| {
        g.surfaces = try remapSurfaces(a, g.surfaces, scene_terrain.zones);
        const items_copy = try a.dupe(@import("../catalog/types/items.zig").Item, g.items);
        for (items_copy) |*item| {
            const vers = try a.dupe(@import("../catalog/types/items.zig").Version, item.versions);
            for (vers) |*v| {
                if (v.unit) |u| v.unit = try remapSubtower(a, u, scene_terrain.zones);
            }
            item.versions = vers;
        }
        g.items = items_copy;
    }

    var new_info = try out.copy(a, base_info);
    var new_meta = try out.copy(a, try base_info.need("meta"));
    try out.put(a, &new_meta, "map", map_name);
    try out.put(a, &new_meta, "source", "maplist");
    if (custom_code.len > 0) try out.put(a, &new_meta, "customMapCode", custom_code);
    try out.put(a, &new_info, "meta", new_meta);
    try out.put(a, &new_info, "layout", geometry);
    try out.put(a, &new_info, "lanes", new_routes.lanes);
    var lengths = out.array(a);
    var leaks = out.object();
    for (new_routes.lanes, new_routes.paths) |lname, p| {
        try out.add(a, &lengths, @as(f64, p.length));
        try out.put(a, &leaks, lname, @as(f64, p.leak));
    }
    try out.put(a, &new_info, "lengths", lengths);
    try out.put(a, &new_info, "leaks", leaks);
    try out.put(a, &new_info, "sites", sites_meta);
    try out.put(a, &new_info, "grid", grid_meta);

    var meta_buf: std.Io.Writer.Allocating = .init(a);
    try std.json.Stringify.value(new_info.v, .{}, &meta_buf.writer);

    // 10. Encode PCAT 117 & self-validate by opening + creating a Match!
    const encoded = try archive.write(&def, new_routes.caches, meta_buf.written());
    defer std.heap.page_allocator.free(encoded);
    const verified = try archive.open(encoded);
    defer verified.release();
    const m = try sim.Match.create(verified, verified.data.setup.seed);
    defer m.destroy();

    try @import("../assets.zig").save(c.io, out_path, encoded);
    try c.line(.{
        .file = out_path,
        .map = map_name,
        .code = custom_code,
        .paths = new_routes.paths.len,
        .areas = scene_terrain.terrain.areas.len,
        .walls = scene_terrain.terrain.walls.len,
        .bytes = encoded.len,
    });
}
