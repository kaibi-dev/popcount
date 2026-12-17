//! BaseGameModel tower set and optional hero. Placement and simulation use
//! the same shape and surface tests, including tower-class restrictions.
const std = @import("std");
const src = @import("source.zig");
const graph = @import("graph.zig");
const out = @import("output.zig");
const area_types = @import("scene.zig").area_types;
const Rules = @import("rules.zig").Rules;
const Selection = @import("knowledge.zig").Selection;
const terrain = @import("../ingest/terrain.zig");
const place = @import("../maps/placement.zig");
const Vec = @import("../core/track.zig").Vec;
const less = @import("../ingest/digest.zig").less;
const Text = src.Text;
const Node = out.Node;
const Allocator = std.mem.Allocator;

fn include(a: Allocator, types: *std.ArrayList(Text), kind: Text) !void {
    for (types.items) |key| if (src.eq(key, kind)) return;
    try types.append(a, kind);
}

pub const Store = struct {
    a: Allocator,
    shop: Node,
    shapes: Node,
    paid: Node,
    prices: Node,
    sites: Node,
    rules: std.ArrayList(terrain.SiteRule) = .empty,
    footprints: std.ArrayList(place.Shape) = .empty,

    pub fn load(a: Allocator, g: *const graph.Graph, towers: *const graph.Index, r: *const Rules, s: *const Selection, hero: ?Text) !Store {
        var store = Store{ .a = a, .shop = out.array(a), .shapes = out.object(), .paid = out.object(), .prices = out.object(), .sites = out.object() };
        var base = try g.root().children("towerSet");
        while (try base.next()) |offer| try store.add(towers, offer, r, s, false);
        if (hero) |name| {
            var options = try g.root().children("heroSet");
            while (try options.next()) |offer| {
                if (!offer.value("towerId").is(name)) continue;
                try store.add(towers, offer, r, s, true);
                if (!store.shapes.has(name)) return error.HeroDisabled;
                break;
            } else return error.UnknownHero;
        }
        return store;
    }

    fn add(store: *Store, towers: *const graph.Index, entry: graph.Record, r: *const Rules, s: *const Selection, hero: bool) !void {
        const t = try towers.get(try entry.text("towerId"));
        const count = try entry.int("towerCount");
        const category = try t.int("towerSet");
        if (count == 0) return;
        const allowed = r.allowed(t.name(), category);
        // A locked shop entry keeps its position and price with zero stock.
        if (!allowed and (hero or !src.eq(r.mode, "Clicks"))) return;
        try store.addEntry(t, r, s, if (allowed) count else 0, hero, allowed);
    }

    pub fn addPower(store: *Store, t: graph.Record, r: *const Rules, s: *const Selection) !void {
        if (try t.int("towerSet") != 64) return error.InvalidPowerTower;
        try store.addEntry(t, r, s, -1, false, false);
    }

    fn addEntry(store: *Store, t: graph.Record, r: *const Rules, s: *const Selection, count: i32, hero: bool, available: bool) !void {
        const a = store.a;
        const category = try t.int("towerSet");
        const key = try t.text("baseId");
        const shape = try t.child("footprint") orelse return error.MissingFootprint;
        if (!shape.is("CircleFootprintModel") and !shape.is("RectangleFootprintModel")) return error.UnknownFootprint;
        for ([_]Text{ "doesntBlockTowerPlacement", "ignoresPlacementCheck", "ignoresTowerOverlap" }) |field| {
            if (!available and src.eq(key, "PortableLakePro") and src.eq(field, "doesntBlockTowerPlacement")) continue;
            if (try shape.flag(field) and (available or !src.eq(key, "SpookyCreature"))) return error.SpecialPlacement;
        }
        const footprint = place.Shape{ .radius = try t.number("radius"), .width = if (shape.has("xWidth")) try shape.number("xWidth") else 0, .height = if (shape.has("yWidth")) try shape.number("yWidth") else 0 };
        var areas = out.array(a);
        var types: std.ArrayList(Text) = .empty;
        for (try t.values("areaTypes")) |v| {
            const i = try v.index();
            if (i >= area_types.len) return error.UnknownAreaType;
            try out.add(a, &areas, area_types[i]);
            try include(a, &types, area_types[i]);
        }
        if (try areas.hasString("ice")) try include(a, &types, "water");
        if (try areas.hasString("waterMermonkey")) try include(a, &types, "land");
        try include(a, &types, "shallowWater");
        std.mem.sortUnstable(Text, types.items, {}, less);
        try store.rules.append(a, .{ .name = key, .radius = footprint.radius, .category = @intCast(category), .types = types.items });
        try store.footprints.append(a, footprint);
        try out.put(a, &store.shapes, key, .{ .name = key, .footprint = .{ .radius = footprint.radius, .nonblocking = shape.truth("doesntBlockTowerPlacement"), .width = if (shape.has("xWidth")) shape.value("xWidth") else graph.Value{ .int = 0 }, .height = if (shape.has("yWidth")) shape.value("yWidth") else graph.Value{ .int = 0 } }, .types = types.items, .category = category });
        const free = try s.free.get(key).value(u32, "charges", 0);
        const price = r.towerCost(try t.number("cost"));
        try out.put(a, &store.prices, key, price);
        if (free > 0) try out.put(a, &store.paid, key, price);
        try out.add(a, &store.shop, .{ .tower = key, .model = t.name(), .price = try s.cost(key, price), .available = available, .hero = hero, .free = free, .remaining = if (count < 0) null else count, .range = t.value("range"), .radius = footprint.radius, .areas = areas });
    }

    pub fn grid(store: *Store, geometry: Node, ground: Node, points: []const Vec) !void {
        const a = store.a;
        const scene = try terrain.load(a, geometry, ground);
        const flags = try a.alloc(u8, store.rules.items.len * points.len);
        const forced: ?usize = for (store.rules.items, 0..) |rule, i| {
            if (src.eq(rule.name, "DungeonStatue")) break i;
        } else null;
        try place.grid(.{ .areas = scene.terrain.areas, .surfaces = try scene.surfaces(a, store.rules.items), .shapes = store.footprints.items, .points = points, .forced_slot = forced }, flags);
        for (store.rules.items, 0..) |rule, i| {
            var row = out.array(a);
            for (points, 0..) |p, j| try out.add(a, &row, .{ .x = out.integral(p.x), .y = out.integral(p.y), .valid = flags[i * points.len + j] != 0 });
            try out.put(a, &store.sites, rule.name, row);
        }
    }
};
