//! Tower-created terrain, bloon zones and links from range to blast radius.
const std = @import("std");
const graph = @import("graph.zig");
const out = @import("output.zig");
const Record = graph.Record;
const Node = out.Node;
const Text = out.Text;
const Allocator = std.mem.Allocator;

fn link(a: Allocator, t: Record, b: Record, traits: *Node) !bool {
    var count: usize = 0;
    var found = false;
    var it = try t.list();
    while (try it.next()) |q| {
        if (!q.has("weapons")) continue;
        var weapons = try q.children("weapons");
        while (try weapons.next()) |w| {
            const e = try w.child("emission");
            const id = try b.int("projectileModel");
            // OnRangeChanged (1062fa0) compares names. Some Paragon
            // records keep a link to the template of a cloned projectile.
            const linked = try b.require("projectileModel");
            const primary = if (try w.child("projectile")) |p| p.id == id or
                (linked.name().len != 0 and std.mem.eql(u8, p.name(), linked.name())) else false;
            const secondary = e != null and e.?.is("MultiEmissionModel") and try e.?.int("secondaryProjectileModel") == id;
            if (primary or secondary) {
                if (!traits.has("radiusLinks")) try out.put(a, traits, "radiusLinks", out.object());
                const links = try out.field(traits, "radiusLinks");
                if (primary) try out.put(a, links, try std.fmt.allocPrint(a, "{d}", .{count}), b.value("projectileRadiusOffset"));
                if (secondary) try out.put(a, links, try std.fmt.allocPrint(a, "{d}.paired", .{count}), b.value("projectileRadiusOffset"));
                found = true;
            }
            count += 1;
        }
    }
    return found;
}

pub fn zone(a: Allocator, b: Record, traits: *Node) !bool {
    const grow = b.is("AddBehaviorToBloonInZoneModel");
    if (grow) {
        const q = try b.only("behaviors") orelse return false;
        if (!q.is("GrowBlockModel")) return false;
    }
    if (b.truth("restrictToConeAngle") or b.truth("speedChange")) return false;
    var invisible = false;
    var exclude = out.array(a);
    var include = out.array(a);
    if (b.truth("bloonTag")) {
        const dst = if (b.truth("inclusive")) &include else &exclude;
        for (try b.values("bloonTags")) |tag| try out.add(a, dst, tag);
    }
    var it = try b.children("filters");
    while (try it.next()) |q| {
        if (q.is("FilterInvisibleModel")) {
            invisible = q.truth("isActive");
        } else if (q.is("FilterOutTagModel")) {
            try out.add(a, &exclude, q.value("tag"));
        } else if (q.is("FilterMoabModel")) {
            try out.add(a, if (q.truth("flip")) &exclude else &include, "Moabs");
        } else if (q.is("FilterWithTagsModel")) {
            const dst = if (q.truth("inclusive")) &exclude else &include;
            for (try q.values("tags")) |tag| try out.add(a, dst, tag);
        } else if (!q.is("FilterWithTagModel") or !(grow and q.truth("growTag"))) return false;
    }
    try out.append(a, traits, "zones", .{
        .name = b.value("mutationId"),
        .radius = b.value("zoneRadius"),
        .bind = b.value("bindRadiusToTowerRange"),
        .offset = b.fallback("radiusOffset", .{ .int = 0 }),
        .grow = grow,
        .scale = b.fallback("speedScale", .{ .int = 1 }),
        .invisible = invisible,
        .exclude = exclude,
        .include = include,
        .follow = b.truth("followAirUnit"),
    });
    return true;
}

pub fn apply(a: Allocator, t: Record, b: Record, traits: *Node) !bool {
    if (b.is("PlacementAreaTypeRangeBuffModel")) {
        var amphibious = false;
        for (try t.values("areaTypes")) |kind| if (try kind.integer() == 6) {
            amphibious = true;
        };
        try out.extend(a, traits, .{ .water = b.value("rangeMultiplier"), .amphibious = amphibious });
    } else if (b.is("CreateNearbyWaterModel") or b.is("FreezeNearbyWaterModel")) {
        try out.put(a, traits, if (b.is("CreateNearbyWaterModel")) "pool" else "ice", b.value("radius"));
        try out.put(a, traits, "height", b.value("areaHeightOffset"));
    } else if (b.is("AddMakeshiftAreaModel") and (try b.int("newAreaType") == 2 or try b.int("newAreaType") == 1 or try b.int("newAreaType") == 7) and !b.truth("lockedArea")) {
        var points = out.array(a);
        var height: f32 = 0;
        for (try b.values("points")) |v| {
            if (v != .tuple or v.tuple.len != 3) return error.InvalidPlatform;
            try out.add(a, &points, v.tuple[0..2]);
            height = try v.tuple[2].number();
        }
        var platform = try out.node(a, .{
            .points = points,
            .height = height,
            .water = try b.int("newAreaType") == 1,
            .shallow = try b.int("newAreaType") == 7,
            .sizes = try b.values("filterInTowerSizes"),
            .sets = try b.values("filterInTowerSets"),
            .exclude = try b.values("filterOutSpecificTowers"),
            .separate = b.value("ignoreZAxisTowerCollision"),
            .sell = b.value("destroyTowersOnAreaWhenSold"),
        });
        if (t.value("baseId").is("PortableLakePro")) try @import("pro_powers.zig").platform(a, t, b, &platform);
        try out.append(a, traits, "platforms", platform);
    } else if (b.is("KeepTowerZAtTerrainHeightModel")) {
        try out.put(a, traits, "terrainHeight", true);
    } else if (b.is("PlacementAreaTypeHeightSettingModel")) {
        try out.put(a, traits, "waterHeight", b.value("waterHeight"));
    } else if (b.is("LinkProjectileRadiusToTowerRangeModel")) {
        return link(a, t, b, traits);
    } else if (b.is("SlowBloonsZoneModel") or b.is("AddBehaviorToBloonInZoneModel")) {
        return zone(a, b, traits);
    } else if (b.is("MoabShoveZoneModel")) {
        var hidden = false;
        var exclude = out.array(a);
        var it = try b.children("filters");
        while (try it.next()) |q| {
            if (q.is("FilterInvisibleModel") and q.truth("isActive")) hidden = true;
            if (q.is("FilterOutTagModel")) try out.add(a, &exclude, q.value("tag"));
        }
        try out.put(a, traits, "shove", .{
            .radius = b.value("range"),
            .moab = b.value("moabPushSpeedScaleCap"),
            .bfb = b.value("bfbPushSpeedScaleCap"),
            .heavy = b.value("zomgPushSpeedScaleCap"),
            .hidden = hidden,
            .exclude = exclude,
        });
    } else return false;
    return true;
}
