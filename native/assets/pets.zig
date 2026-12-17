//! Beast Handler leashes and pet attacks. Pet projectiles are credited to
//! the handler while retaining distinct origins, cooldowns and merge ranges.
const std = @import("std");
const out = @import("output.zig");
const graph = @import("graph.zig");
const filter = @import("filters.zig");
const resolve = @import("resolve.zig");
const Compiler = @import("compiler.zig").Compiler;
const Record = graph.Record;
const Text = out.Text;
const Node = out.Node;
const Allocator = std.mem.Allocator;

fn modifiers(a: Allocator, p: Record, field: Text) !Node {
    var mods = out.array(a);
    for ([_]Text{ field, "regrowDamageModifierModel" }) |key| if (try p.child(key)) |m| try out.add(a, &mods, try filter.modifier(a, m));
    return mods;
}

fn falcon(a: Allocator, t: Record) !Node {
    const attack = try t.behavior("AttackAirUnitModel") orelse return error.MissingPetAttack;
    const p = try attack.behavior("GyrfalconPatternModel") orelse return error.MissingPattern;
    const filters = try attack.behavior("AttackFilterModel") orelse return error.MissingPetFilter;
    const invisible = try filters.find("filters", "FilterInvisibleModel") orelse return error.MissingPetFilter;
    const initial = try p.require("initialDamageModel");
    const grapple = try p.require("grapplingDamageModel");
    // GyrfalconPattern.UpdateGrappleDamage (10f8d00) uses the capped
    // initial damage with grapple-specific immunity and modifiers.
    const mods = try modifiers(a, p, "initialDamageMoabModifierModel");
    const other = try modifiers(a, p, "grapplingDamageMoabModifierModel");
    const digest = @import("../ingest/digest.zig").digest;
    if (try initial.int("immuneBloonProperties") != try grapple.int("immuneBloonProperties") or
        !std.mem.eql(u8, try digest(a, mods), try digest(a, other))) return error.UnsupportedPetDamage;
    var penalties = out.array(a);
    for ([_]Text{ "leadPiercePenalty", "ceramicPiercePenalty", "moabPiercePenalty", "bfbPiercePenalty", "zomgPiercePenalty", "ddtPiercePenalty" }) |field| try out.add(a, &penalties, p.value(field));
    const rule = try out.node(a, .{
        .speed = p.value("maxSpeed"),
        .pursue = p.value("bloonTargetSpeedMultiplier"),
        .heavy = p.value("moabSpeedScale"),
        .snap = p.value("snapDistance"),
        .idle_min = p.value("idleMinTimeFrames"),
        .idle_max = p.value("idleMaxTimeFrames"),
        .adjacent = p.value("enableAdjacentHover"),
        .offset = p.value("initialYOffset"),
        .interval = p.value("grappleDamageRateFrames"),
        .chain = if (p.truth("keepPickingUpBloons")) p.value("keepPickingBloonsRange") else graph.Value{ .int = 0 },
        .penalties = penalties,
    });
    return out.node(a, .{
        .falcon = rule,
        .attackRange = attack.value("range"),
        .throughWalls = attack.value("attackThroughWalls"),
        .suppliesRange = attack.value("addsToSharedGrid"),
        .targetFilter = try filter.describe(a, filters, .{}),
        .camo = !invisible.truth("isActive"),
        .modifiers = mods,
        .damage = @as(i32, @intFromFloat(try initial.number("damage"))),
        .distribute = initial.value("distributeToChildren"),
        .immune = initial.value("immuneBloonProperties"),
        .pierce = try p.number("grabAmount") + try p.number("extraGrabAmount"),
        .rate = p.value("cooldown"),
        .rateFrames = p.value("cooldownFrames"),
        .projectileRadius = p.value("grabRadius"),
        .stationary = true,
        .lifespanFrames = 1,
        .upgrades = out.array(a),
    });
}

fn leashes(a: Allocator, t: Record) !Node {
    var result = out.object();
    var it = try t.list();
    while (try it.next()) |attack| {
        if (!attack.has("weapons") or std.mem.indexOf(u8, attack.name(), "PetSpawnerAttack") == null) continue;
        const path = for ([_]Text{ "Piranha", "Microraptor", "Gyrfalcon" }, [_]Text{ "0", "1", "2" }) |kind, key| {
            if (std.mem.indexOf(u8, attack.name(), kind) != null) break key;
        } else return error.UnknownPet;
        var layout = try out.node(a, .{ .reach = attack.value("range") });
        if (try attack.behavior("RandomPositionModel")) |p| try out.extend(a, &layout, .{
            .start = p.value("minDistance"),
            .end = p.value("maxDistance"),
            .spacing = p.value("pointDistance"),
            .radius = p.value("targetRadius"),
            .ideal = p.value("idealDistanceWithinTrack"),
            .category = t.value("towerSet"),
            .area = try std.ascii.allocLowerString(a, try p.text("areaType")),
        });
        try out.put(a, &result, path, layout);
    }
    return result;
}

pub fn apply(c: *const Compiler, t: Record, b: Record, traits: *Node) !bool {
    const a = c.a;
    var pets = out.array(a);
    const sites = try leashes(a, t);
    try out.put(a, traits, "leashes", sites);
    for ([_]Text{ "towerModel", "towerModelSecond" }) |key| {
        const child = try b.child(key) orelse continue;
        const spec = try child.behavior("BeastHandlerPetModel") orelse return error.MissingPet;
        const path = try spec.int("path");
        const layout = if (spec.truth("canMove")) try sites.need(try std.fmt.allocPrint(a, "{d}", .{path})) else Node{};
        var shot: Node = undefined;
        if (path == 2) {
            shot = try falcon(a, child);
        } else {
            var raw = try c.tower(child);
            try out.put(a, &raw, "blockSelling", false);
            shot = try resolve.profile(a, raw);
            for (try raw.get("traits").items("abilities")) |ability| {
                var linked = try out.copy(a, ability);
                try out.put(a, &linked, "pet", path);
                try out.append(a, traits, "abilities", linked);
            }
        }
        if (shot.get("additional").nonempty()) return false;
        out.remove(&shot, "remainingBehaviors");
        out.remove(&shot, "traits");
        try out.add(a, &pets, .{
            .path = path,
            .tier = spec.value("tier"),
            .name = child.value("baseId"),
            .layout = layout,
            .power = spec.value("basePower"),
            .maximum = spec.value("maxPower"),
            .count = spec.value("requiredCount"),
            .rate = spec.value("cooldownScaleRange"),
            .pierce = spec.value("pierceRange"),
            .damage = spec.value("damageRange"),
            .stun = spec.value("stunBonusDivideMicroraptor"),
            .enabled = spec.value("enableContribution"),
            .knockback = spec.value("thrashKnockbackLifetimeRange"),
            .speed = spec.value("speedRangeGyrfalcon"),
            .attack = shot,
        });
    }
    try out.put(a, traits, "pets", pets);
    return true;
}
