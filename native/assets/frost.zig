//! Extraction for Silas's linked rime, freeze and blast effects.
const graph = @import("graph.zig");
const out = @import("output.zig");
const Record = graph.Record;
const Compiler = @import("compiler.zig").Compiler;
const Node = out.Node;

pub fn rime(c: *const Compiler, q: Record, depth: u8) !Node {
    const a = c.a;
    const amount = try q.behavior("IncreaseDamageFromTypeModel") orelse return .{};
    const base = try q.number("speedModifier");
    if (base <= 0 or !amount.truth("useOriginalType")) return .{};
    var adjustments = out.array(a);
    inline for (.{ "Moab", "Ddt", "Bfb", "Zomg" }, .{ "moab", "ddt", "bfb", "zomg" }) |tag, field| {
        try out.add(a, &adjustments, .{
            .tags = .{tag},
            .speed = try q.number(field ++ "SpeedModifier") / base,
        });
    }
    const freeze = .{
        .kind = "FreezeModel",
        .id = q.value("freezeMutationId"),
        .frames = try q.frames("freezeLifespan"),
        .layers = q.value("freezeLayers"),
        .speed = q.value("freezeSpeed"),
        .moabs = q.value("canFreezeMoabs"),
        .blockGrowth = q.truth("growBlockModel"),
    };
    return out.node(a, .{
        .slow = .{
            .kind = "SlowModel",
            .id = q.value("rimeMutationId"),
            .frames = 2147483647,
            .layers = 2147483647,
            .speed = base,
            .adjustments = adjustments,
            .coldBonus = out.integral(try amount.number("amount")),
        },
        .freeze = freeze,
        .burst = try c.shot(try q.require("explosionProjectileModel"), try q.child("explosionEmissionModel"), depth + 1),
    });
}

fn shard(c: *const Compiler, q: Record) !Node {
    const a = c.a;
    const p = try q.require("iceFragmentProjectileModel");
    const motion = try p.behavior("TrackManuallyGivenTargetModel") orelse return error.InvalidFragment;
    var raw = try c.shot(p, null, 0);
    try out.extend(a, &raw, .{
        .behaviors = try out.without(a, raw.get("behaviors"), "TrackManuallyGivenTargetModel"),
        .projectileSpeed = motion.value("maximumSpeed"),
        .lifespanFrames = try motion.frames("projectileLifeSpan"),
    });
    var rings = out.array(a);
    inline for (.{ "inner", "middle", "outer" }, .{ "Inner", "Middle", "Outer" }) |key, label| {
        const turns = try q.number(key ++ "OrbitRotationTime");
        const radius = try q.number(key ++ "OrbitDistance");
        if (turns <= 0) return error.InvalidFragment;
        var speed = radius * @as(f32, @import("std").math.tau) / turns * (1.0 / 60.0);
        if (q.truth("is" ++ label ++ "OrbitCounterClockwise")) speed = -speed;
        try out.add(a, &rings, .{
            .speed = speed,
            .radius = radius,
            .limit = q.value("max" ++ label ++ "OrbitShards"),
            .tier = q.value(key ++ "OrbitMinimumTowerTier"),
        });
    }
    return out.node(a, .{
        .shot = try @import("projectile.zig").resolve(a, raw, 0),
        .levels = q.value("iceFragmentLevel"),
        .minimum = try motion.number("minumumSpeed") * (1.0 / 60.0),
        .acceleration = try motion.number("accelerationSpeed") * (1.0 / 60.0),
        .rings = rings,
    });
}

pub fn support(c: *const Compiler, b: Record, traits: *Node) !bool {
    if (!b.any(&.{ "SilasIceFragmentsModel", "AddBehaviorToTowerTypeSupportModel", "AddBehaviorToTowerSupportModel", "SilasIceMonkeyUpgradeLockModel", "FreezeDurationSupportModel", "ScaleHeroXpWithTowerCountModel", "DiscountZoneModel" })) return false;
    const a = c.a;
    if (!traits.has("winter")) try out.put(a, traits, "winter", out.object());
    const w = try out.field(traits, "winter");
    if (b.is("SilasIceFragmentsModel")) {
        // OnProjectilesCreated (10bff90) explicitly requires an IceMonkey.
        return true;
    } else if (b.is("SilasIceMonkeyUpgradeLockModel")) {
        return true;
    } else if (b.is("AddBehaviorToTowerTypeSupportModel") and b.value("towerTypeIds").is("IceMonkey")) {
        const child = try b.behavior("SilasIceFragmentsModel") orelse return false;
        try out.put(a, w, "fragments", try shard(c, child));
    } else if (b.is("AddBehaviorToTowerSupportModel") and b.truth("isGlobal") and try b.behavior("SilasIceMonkeyUpgradeLockModel") != null) {
        try out.put(a, w, "extra", true);
    } else if (b.is("ScaleHeroXpWithTowerCountModel")) {
        try out.put(a, w, "xp", .{
            .towers = try @import("scene.zig").csv(a, try b.text("towerIds")),
            .tier = b.value("tier"),
            .rate = try b.number("percentPerTower") / 100,
            .cap = try b.number("maxPercent") / 100,
        });
    } else if (b.is("FreezeDurationSupportModel") and b.truth("isGlobal")) {
        try out.put(a, w, "duration", b.value("multiplier"));
    } else if (b.is("DiscountZoneModel") and b.truth("isGlobal") and b.value("towerBaseIds").is("IceMonkey") and try b.int("tierMin") == 5 and try b.int("tierCap") == 5) {
        try out.put(a, w, "discount", b.value("discountMultiplier"));
    } else return false;
    return true;
}

pub fn frostbite(c: *const Compiler, m: Record) !Node {
    const change = try m.behavior("ChangeDamageTypeModel") orelse return .{};
    const mutate = try m.behavior("MutateProjectileOnAbilityModel") orelse return .{};
    const behavior = try mutate.require("projectileBehaviorModel");
    if (!behavior.is("DetonateEffectModel") or !behavior.value("effectMutationIds").is("Freeze")) return .{};
    return out.node(c.a, .{
        .kind = "frostbite",
        .duration = change.value("lifespanFrames"),
        .immune = change.value("immuneBloonProperties"),
        .damage = behavior.value("damagePerSecondRemaining"),
    });
}
