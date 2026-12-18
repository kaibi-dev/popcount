//! Child units share the parent's graph, including targeting and terrain.
const std = @import("std");
const graph = @import("../catalog/catalog.zig");
const json = @import("json.zig");
const Text = json.Text;
const Node = json.Node;
const Builder = @import("attacks.zig").Builder;
const terrain = @import("terrain.zig");
const air = @import("../catalog/types/air.zig");
const child = @import("../catalog/types/deployments.zig").Subtower;
const Target = @import("../catalog/model.zig").Target;

// Child attacks are flattened into weapon indices during ingestion. Inspect
// the export first, while the owning unit and remaining model names exist.
pub const ChildAudit = struct {
    inspected: usize = 0,
    gaps: std.StringArrayHashMapUnmanaged(usize) = .empty,

    pub fn inspect(self: *ChildAudit, a: std.mem.Allocator, node: Node) !void {
        switch (node.v) {
            .array => for (try node.list()) |child_node| try self.inspect(a, child_node),
            .object => {
                const attack = node.get("attack");
                if (attack.v == .object) {
                    self.inspected += 1;
                    for (try attack.items("remainingBehaviors")) |entry| {
                        const name = try entry.string();
                        if (known(name)) continue;
                        const result = try self.gaps.getOrPut(a, name);
                        if (!result.found_existing) result.value_ptr.* = 0;
                        result.value_ptr.* += 1;
                    }
                }
                for (try node.keys()) |key| try self.inspect(a, node.get(key));
            },
            else => {},
        }
    }

    fn known(name: Text) bool {
        // These are presentation or already represented by the child unit,
        // spawner, motion, credit and expiry rules outside its weapon list.
        for ([_]Text{
            "Assets_Scripts_Models_Towers_Behaviors_CreateEffectOnExpireModel",
            "CircleFootprintModel",
            "CreditPopsToParentTowerModel",
            "SavedSubTowerModel",
            "IgnoreTowersBlockerModel",
            "TowerExpireModel",
            "TowerExpireOnParentDestroyedModel",
            "TowerExpireOnParentUpgradedModel",
            "PathMovementFromScreenCenterModel",
            "OrbitingTowerModel",
            "DroneIdleModel", // assets/drones and air/drones
            "UseParentVisibilityModel", // BottleHotSauce in sim/binding
            "CreateProjectileOnTowerDestroyModel",
            "LinkProjectileRadiusToTowerRangeModel",
        }) |key| if (json.eq(name, key)) return true;
        return false;
    }
};

pub fn aircraft(b: *Builder, r: Node) !?air.Config {
    if (!r.exists()) return null;
    var cfg = air.Config{ .speed = try r.read(f32, "speed"), .turn = try r.read(f32, "turn") };
    const kind = r.get("kind");
    if (kind.is("plane")) {
        const paths = r.get("paths");
        const modes = try paths.keys();
        const patterns = try b.a.alloc(air.Pattern, modes.len);
        for (modes, patterns) |key, *out| {
            const spec = paths.get(key);
            out.* = .{ .mode = std.meta.stringToEnum(Target, key) orelse return error.InvalidAircraft, .plane = .{ .width = try (try spec.at(0)).number(f32), .height = try (try spec.at(1)).number(f32), .reverse = try (try spec.at(2)).scalar(bool), .catch_up = try r.read(f32, "catchUp"), .take_off = try r.read(f32, "takeOff"), .exponent = try r.read(f32, "exponent") } };
        }
        cfg.patterns = patterns;
        if (r.get("wing").exists()) cfg.wing = try r.get("wing").decode(b.a, @import("../catalog/types/aircraft.zig").Wingmonkey.Config);
    } else if (kind.is("jet")) {
        cfg.jet = try r.get("jet").decode(b.a, @import("../catalog/types/aircraft.zig").Jet.Config);
        cfg.lock = true;
    } else if (kind.is("heli")) {
        cfg.heli = try r.record(b.a, air.Heli, .{ .switch_distance = try r.read(f32, "switch"), .repel_radius = try r.read(f32, "repelRadius"), .repel_force = try r.read(f32, "repelForce"), .end_force = try r.read(f32, "endForce") });
    } else if (kind.is("hover")) {
        cfg.hover = try r.get("hover").record(b.a, @import("../catalog/types/aircraft.zig").Hover.Setup, .{ .reach = 0 });
        cfg.lock = try r.get("hover").flag("lock");
    } else if (kind.is("circle")) {
        cfg.circle = try r.read(f32, "radius");
    } else if (kind.is("fighter")) {
        cfg.fighter = try r.get("fighter").decode(b.a, @FieldType(air.Config, "fighter"));
    } else return error.UnsupportedAircraft;
    return cfg;
}

pub fn unit(b: *Builder, r: Node) !child.Spec {
    const q = r.get("attack");
    const zone = r.get("landing");
    var landing: ?child.Landing = null;
    if (zone.exists()) {
        const rule = terrain.SiteRule{ .name = try zone.str("name"), .radius = try zone.read(f32, "radius"), .category = try zone.read(u32, "category"), .types = &.{ "land", "shallowWater" } };
        landing = try zone.record(b.a, child.Landing, .{ .surfaces = try b.scene.surfaces(b.a, &.{rule}) });
    }
    return r.record(b.a, child.Spec, .{ .landing = landing, .weapons = try b.weapons(q), .aircraft = try aircraft(b, q.get("traits").get("air")), .mode = try (try q.get("targets").at(0)).scalar(Target), .height = try q.value(f32, "ejectZ", 0) });
}

pub fn drones(b: *Builder, r: Node) !@import("../catalog/types/aircraft.zig").Drones.Fleet {
    return r.record(b.a, @import("../catalog/types/aircraft.zig").Drones.Fleet, .{
        .unit = try unit(b, r.get("unit")),
    });
}

pub fn squadron(b: *Builder, r: Node) !graph.Squadron {
    const q = r.get("attack");
    return r.record(b.a, graph.Squadron, .{
        .aircraft = try aircraft(b, q.get("traits").get("air")) orelse return error.InvalidAircraft,
        .weapons = try b.weapons(q),
        .mode = try (try q.get("targets").at(0)).scalar(Target),
    });
}

pub fn handler(b: *Builder, t: Node) !?@import("../catalog/types/companions.zig").Handler.Config {
    const r = t.get("leashes");
    if (!r.exists()) return null;
    var omit: std.ArrayList(u32) = .empty;
    for (b.layers.info, 0..) |l, i| if (std.mem.indexOf(u8, l.base, "Zomg") != null) {
        try omit.append(b.a, @intCast(i));
    };
    return .{ .layouts = .{ if (r.has("0")) try b.deployment(r.get("0")) else null, if (r.has("1")) try b.deployment(r.get("1")) else null }, .reach = try r.get("2").value(f32, "reach", 0), .pets = try t.get("pets").decode(b.a, []const @import("../catalog/types/companions.zig").Handler.Model), .large = try b.layers.tag("Bfb") | try b.layers.tag("Ddt") | try b.layers.tag("Zomg"), .excluded = omit.items };
}

pub fn sequence(b: *Builder, r: Node) !@import("../catalog/types/deployments.zig").Engineer.Sequence {
    const engine = @import("../catalog/types/deployments.zig").Engineer;
    const list = try r.items("towers");
    const designs = try b.a.alloc(engine.Design, list.len);
    for (designs, list) |*d, z| d.* = .{ .unit = try unit(b, z), .explosion = try b.register(z.get("explosion"), .payload) };
    return r.record(b.a, engine.Sequence, .{ .towers = designs });
}
