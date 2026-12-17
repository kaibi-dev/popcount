//! Power Pro tower models are hidden shop profiles. Their activations
//! retain model-defined radii, mutator IDs and single-path upgrade rules.
const std = @import("std");
const graph = @import("graph.zig");
const out = @import("output.zig");
const Record = graph.Record;
const Node = out.Node;
const Allocator = std.mem.Allocator;

pub fn boost(a: Allocator, b: Record) !Node {
    if (!b.truth("useTowerRange") or b.truth("filters")) return .{};
    const buff = if (b.is("ActivateRateSupportZoneModel"))
        try out.node(a, .{ .kind = "rate", .value = b.value("rateModifier") })
    else if (b.is("ActivateRangeSupportZoneModel") and try b.number("multiplier") == 0)
        try out.node(a, .{ .kind = "rangeAdd", .value = b.value("additive") })
    else if (b.is("ActivateVisibilitySupportZoneModel"))
        try out.node(a, .{ .kind = "visibility", .value = 1 })
    else if (b.is("ActivateSpreadSupportZoneModel"))
        try out.node(a, .{ .kind = "spread", .value = b.value("spreadModifier") })
    else if (b.is("ActivateTowerDamageSupportZoneModel"))
        try out.node(a, .{ .kind = "damage", .value = b.value("damageIncrease") })
    else if (b.is("ActivateAttackCollisionSupportZoneModel"))
        try out.node(a, .{ .kind = "attackCollision", .value = 1 })
    else if (b.is("ActivateIgnoreStunSupportZoneModel") and try b.contains("stunMutators", "TowerStun") and try b.contains("stunMutators", "DynamiteBloonStun"))
        try out.node(a, .{ .kind = "ignoreStun", .value = 1 })
    else
        return .{};
    return out.node(a, .{
        .kind = "zone",
        .duration = try b.frames("lifespan"),
        .name = b.value("mutatorId"),
        .base = out.array(a),
        .tiers = out.array(a),
        .local = true,
        .follow = true,
        .buff = buff,
        .own = b.truth("canEffectThisTower") or b.truth("canAffectThisTower"),
        .normal = b.truth("replaceImmuneBloonProperties") and try b.int("immuneBloonProperties") == 0,
    });
}

// The pool and diving board have separate Area IDs. RestrictToAreas
// matches the AddMakeshiftArea suffix, independently of their overlap.
pub fn platform(a: Allocator, t: Record, area: Record, dest: *Node) !void {
    var it = try t.list();
    while (try it.next()) |b| {
        if (!b.any(&.{ "MakeshiftAreaRangeSupportModel", "MakeshiftAreaFootprintSupportModel", "MakeshiftAreaAcidicMixtureSupportModel" })) continue;
        const filter = try b.text("restrictToAreas");
        if (filter.len != 0 and !std.mem.endsWith(u8, area.name(), filter)) continue;
        if (b.is("MakeshiftAreaRangeSupportModel")) {
            const rule = try b.find("filters", "FilterTowerByPlaceableAreaModel") orelse return error.MissingPlatformFilter;
            const types = try rule.values("areaTypes");
            if (types.len != 1) return error.UnknownPlatformFilter;
            const water = try types[0].integer() == 1;
            if (water == rule.truth("exclusive") or (!water and try types[0].integer() != 2)) return error.UnknownPlatformFilter;
            try out.put(a, dest, if (water) "water_range" else "land_range", b.value("rangeMultiplier"));
        } else if (b.is("MakeshiftAreaFootprintSupportModel")) {
            try out.put(a, dest, "scale", b.value("sizeMultiplier"));
        } else {
            const ammo = try b.require("acidicMixtureCheckModel");
            try out.put(a, dest, "coating", .{
                .ammo = ammo.value("maxCount"),
                .cap = b.value("maxAmmo"),
                .refresh = if (b.truth("canRefreshOnCooldown")) try b.frames("refreshCooldown") else 0,
            });
        }
    }
}

pub fn bot(t: Record) bool {
    return t.value("baseId").is("TechBotPrime") or t.value("baseId").is("TechBot");
}

// The selector is a real attack row but carries zero weapons. Its two
// settings toggle a point on the map, so expose them as Ambush commands.
pub fn selector(q: Record) !bool {
    const points = try q.behavior("AmbushPointsSettingModel") orelse return false;
    const clear = try q.behavior("NoAmbushSettingModel") orelse return error.MissingTechSelector;
    if ((try q.values("weapons")).len != 0 or try q.number("range") != 0 or !points.truth("isSelectable") or !clear.truth("isSelectable")) return error.UnknownTechSelector;
    return true;
}

pub fn tech(a: Allocator, t: Record) !Node {
    var result = out.object();
    var link: ?Record = null;
    var radius: ?f32 = null;
    var has_settings = false;
    var it = try t.list();
    while (try it.next()) |b| {
        if (b.is("AttackModel")) has_settings = try selector(b);
        if (b.is("TechAmbushBotSpawnerModel")) {
            const sentry = try b.require("tower");
            const cap = try b.int("towerLimit");
            if (cap < 1 or cap > 6 or b.truth("withinTowerRange")) return error.InvalidAmbushBot;
            try out.extend(a, &result, .{ .sentries = cap, .range = sentry.value("range") });
        }
        if (b.is("TechBotTriggerToggleModel")) try out.put(a, &result, "manual", true);
        if (!b.is("AbilityModel")) continue;
        var actions = try b.list();
        while (try actions.next()) |v| {
            if (v.is("TechBotLinkModel")) {
                link = v;
            } else if (v.is("AmbushTechModel")) {
                radius = try v.number("radius");
            } else if (v.is("TechLinkAbilityProjectileDamageModel")) {
                try out.put(a, &result, "linked_damage", v.value("abilityDamageModifier"));
            } else if (v.is("TechLinkActivateTowerDamageModel")) {
                try out.put(a, &result, "all_damage", v.value("abilityDamageModifier"));
            } else if (v.is("TechLinkCooldownScaleModel")) {
                try out.put(a, &result, "cooldown_speed", v.value("abilityCooldownSpeedScale"));
            } else if (v.is("TechLinkTriggerUnlinkedAbilityModel")) {
                try out.put(a, &result, "echo", true);
            } else if (v.is("TechLinkActivateRadiusModel")) {
                try out.extend(a, &result, .{
                    .timer = try v.frames("cooldownReductionTimer"),
                    .chance = v.value("cooldownReductionChance"),
                    .reduction = try v.frames("cooldownReductionAmount"),
                    .skip = v.value("towersSkipCooldownPercent"),
                });
            }
        }
    }
    const limits = link orelse return error.MissingTechBotLink;
    const capacity = try limits.int("linkedTowerMax");
    if (capacity < 1 or capacity > 3 or has_settings != (radius != null)) return error.UnknownTechSelector;
    try out.extend(a, &result, .{
        .capacity = capacity,
        .ambush = if (has_settings and limits.truth("ambushTechActive")) radius.? else 0,
        .radius = limits.value("activateInRadius"),
        .zone = limits.value("zoneActive"),
    });
    return result;
}

pub fn collection(a: Allocator, b: Record) !Node {
    if (b.truth("towerFilter")) return error.UnknownCollectionFilter;
    return out.node(a, .{
        .collect = b.value("collectRange"),
        .lerp = b.value("lerpMultiplier"),
        .wait = b.value("minEmitWaitTimeFrames"),
        .count = b.value("countCollectedCash"),
        .radius = if (b.truth("useTowerRange")) @as(f32, 0) else try b.number("attractRange"),
    });
}

pub fn farmer(a: Allocator, t: Record) !Node {
    var result = out.object();
    var it = try t.list();
    var camo = out.object();
    while (try it.next()) |b| {
        if (b.is("AttackModel")) {
            var weapons = try b.children("weapons");
            while (try weapons.next()) |w| {
                if (try w.behavior("BananaPeelLimitProjectileModel")) |limit| {
                    const shot = try w.require("projectile");
                    if (!limit.value("projectileId").is(try shot.text("id"))) return error.InvalidPeelShot;
                    try out.put(a, &result, "peels", limit.value("bananasRequired"));
                }
            }
        } else if (b.is("BananaFarmerCamoBananasModel")) {
            const weapon = try b.require("camoBananaWeaponModel");
            const shot = try weapon.require("projectile");
            const pickup = try shot.behavior("PickupModel") orelse return error.InvalidCamoBanana;
            const pay = try shot.behavior("CashModel") orelse return error.InvalidCamoBanana;
            const lifespan = try shot.behavior("AgeModel") orelse return error.InvalidCamoBanana;
            const motion = try shot.behavior("ArriveAtTargetModel") orelse return error.InvalidCamoBanana;
            const rate = try weapon.behavior("EmissionsPerRoundFilterModel") orelse return error.InvalidCamoBanana;
            if (!pickup.truth("isCamoPickup") or try pay.number("maximum") != try pay.number("minimum")) return error.InvalidCamoBanana;
            try out.extend(a, &camo, .{
                .farms = b.value("camoBananaFarmCount"),
                .count = rate.value("count"),
                .amount = pay.value("minimum"),
                .delay = try pickup.frames("delay"),
                .duration = try lifespan.frames("lifespan"),
                .velocity = motion.value("altSpeed"),
            });
        } else if (b.is("CollectCashZoneModel") and b.truth("onlyAttractsCamo")) {
            try out.put(a, &camo, "rules", try collection(a, b));
        } else if (b.is("BananaFarmerRegrowBananasModel")) {
            const peel = try b.require("regrowBananaSkinModel");
            const life = try peel.behavior("AgeModel") orelse return error.InvalidPeelShot;
            try out.extend(a, &result, .{ .regrow = b.value("regrowPerBanana"), .bureau = b.value("isBananaIntelligenceBureau"), .peel_duration = try life.frames("lifespan") });
        } else if (b.is("MonkeyBankerModel")) {
            try out.put(a, &result, "bank", .{
                .base = b.value("bankIncomeMultiplierBase"),
                .step = b.value("bankIncomeMultiplierPerStack"),
                .max = b.value("bankIncomeMaxStacks"),
                .deposit = b.value("bankInstaDepositAmount"),
                .increment = b.value("bankInstaDepositStackAmount"),
                .cap = b.value("bankInstaDepositMaxStackAmount"),
            });
        }
    }
    if (camo.nonempty()) try out.put(a, &result, "camo", camo);
    return result;
}
