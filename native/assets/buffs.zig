//! Support filters retain their intersections. Each base-id list is a union,
//! and all lists, tower sets and tier bounds must hold for the recipient.
const std = @import("std");
const graph = @import("graph.zig");
const out = @import("output.zig");
const src = @import("source.zig");
const Compiler = @import("compiler.zig").Compiler;
const Value = graph.Value;
const Record = graph.Record;
const Text = out.Text;
const Node = out.Node;
const Allocator = std.mem.Allocator;

const support = [_][2]Text{
    .{ "RangeSupportModel", "range" },
    .{ "RateSupportModel", "rate" },
    .{ "RateSupportExplosiveModel", "rate" },
    .{ "DamageModifierSupportModel", "damageModifier" },
    .{ "SubCommanderSupportModel", "commander" },
    .{ "SupportRemoveFilterOutTagModel", "mib" },
    .{ "DamageSupportModel", "damage" },
    .{ "TargetSupplierSupportModel", "elite" },
    .{ "PierceSupportModel", "pierce" },
    .{ "ProjectileSpeedSupportModel", "speed" },
    .{ "VisibilitySupportModel", "visibility" },
    .{ "DamageTypeSupportModel", "damageType" },
    .{ "FreeUpgradeSupportModel", "freeTier" },
    .{ "AbilityCooldownScaleSupportModel", "cooldown" },
    .{ "MonkeyCityIncomeSupportModel", "income" },
};
pub fn tiers(q: Record) ![3][2]i32 {
    var limits: [3][2]i32 = undefined;
    inline for (.{ "path1", "path2", "path3" }, 0..) |prefix, i| {
        limits[i] = .{ try q.int(prefix ++ "MinTier"), try q.int(prefix ++ "MaxTier") };
    }
    return limits;
}

fn general(a: Allocator, t: Record, b: Record, traits: *Node, category: Text) !bool {
    var kind = category;
    var sets = out.array(a);
    var bases = out.array(a);
    var result = out.object();
    var filters = try b.children("filters");
    while (try filters.next()) |q| {
        if (q.is("FilterTowerParentModel") and t.value("baseId").is("TranceTotem")) continue;
        if (q.is("FilterHighestTowerTierModel") and !q.truth("forTowerIds") and !q.truth("applyFilterToHeroLevel")) {
            try out.put(a, &result, "highest", .{ q.value("minTier"), q.value("maxTier") });
        } else if (q.is("FilterInTowerTiersModel") and !q.truth("forTowerIds")) {
            try out.put(a, &result, "tiers", try tiers(q));
        } else if (q.is("FilterTowerByPlaceableAreaModel")) {
            const areas = try q.values("areaTypes");
            if (areas.len != 1 or try areas[0].integer() != 1) return false;
            try out.extend(a, &result, .{ .water = true, .exclusive = q.value("exclusive") });
        } else if (q.is("FilterParagonModel") and q.truth("inclusive") == b.truth("onlyAffectParagon")) {
            continue;
        } else if (q.is("FilterInSetModel")) {
            try out.add(a, &sets, q.value("towerSet"));
        } else if (q.is("FilterInBaseTowerIdModel")) {
            try out.add(a, &bases, try q.values("baseIds"));
        } else return false;
    }
    var value = Value{ .int = 1 };
    if (b.is("SubCommanderSupportModel")) {
        value = b.value("damageScale");
        try out.extend(a, &result, .{ .pierce = b.value("pierceIncrease"), .damage = b.value("damageIncrease") });
    } else if (b.is("SupportRemoveFilterOutTagModel")) {
        const tag = b.value("removeScriptWithSupportMutatorId");
        kind = if (tag.is("MibMutator")) "mib" else if (tag.is("HitBlack")) "hitBlack" else return false;
    } else if (b.is("DamageModifierSupportModel")) {
        try out.put(a, &result, "modifier", try @import("filters.zig").modifier(a, try b.require("damageModifierModel")));
    } else if (b.is("TargetSupplierSupportModel")) {
        const supplier = try b.child("targetSupplier") orelse return false;
        if (supplier.is("TargetSniperParagonTargetingModel") and supplier.truth("isTargetTowerParagon") and supplier.value("targetTowerBaseId").is("SniperMonkey")) {
            kind = "sniperFocus";
        } else if (supplier.is("TargetEliteTargettingModel")) {
            value = supplier.value("percentageThroughMap");
        } else return false;
    } else if (b.is("AbilityCooldownScaleSupportModel")) {
        value = .{ .float = try b.number("abilityCooldownSpeedScale") - 1 };
    } else {
        const key = if (b.is("FreeUpgradeSupportModel")) "upgrade" else if (b.is("PierceSupportModel")) "pierce" else if (b.is("DamageTypeSupportModel")) "immuneBloonProperties" else if (b.is("DamageSupportModel")) "increase" else if (b.is("MonkeyCityIncomeSupportModel")) "incomeModifier" else "multiplier";
        value = b.fallback(key, .{ .int = if (b.is("RangeSupportModel")) 0 else 1 });
    }
    var name = b.kind();
    for ([_]Text{ "mutatorId", "removeScriptWithSupportMutatorId", "uniqueMutatorId" }) |key| {
        if (b.truth(key)) {
            name = try b.text(key);
            break;
        }
    }
    try out.extend(a, &result, .{
        .kind = kind,
        .name = name,
        .value = value,
        .additive = b.fallback("additive", .{ .int = 0 }),
        .priority = b.fallback("priority", .{ .int = 0 }),
        .unique = if (b.has("isUnique")) b.truth("isUnique") else !b.value("mutatorId").is("SkyWarden:RangeSupport"),
        .stacks = if (b.value("mutatorId").is("SkyWarden:RangeSupport")) try b.int("maxStacks") else 0,
        .sets = sets,
        .bases = bases,
        .own = b.truth("appliesToOwningTower"),
        .paragon = b.truth("onlyAffectParagon"),
        .radius = if (b.truth("isCustomRadius")) b.value("customRadius") else null,
        .everywhere = b.truth("isGlobal"),
    });
    try out.append(a, traits, "buffs", result);
    return true;
}

fn stack(a: Allocator, b: Record, traits: *Node) !bool {
    var it = try b.children("filters");
    var bases: ?Record = null;
    var tier: ?Record = null;
    while (try it.next()) |q| {
        if (q.is("FilterInBaseTowerIdModel")) bases = q else if (q.is("FilterInTowerTiersModel")) tier = q else return false;
    }
    if (tier == null or bases == null) return false;
    try out.put(a, traits, "stack", .{
        .ids = try bases.?.values("baseIds"),
        .multiplier = b.value("rangeMultiplier"),
        .limit = b.value("maxStacks"),
        .name = b.value("mutatorId"),
        .tiers = try tiers(tier.?),
    });
    return true;
}

fn nested(a: Allocator, b: Record, traits: *Node) !bool {
    if (try b.behavior("SupportRemoveFilterOutTagModel")) |q| {
        if (q.value("removeScriptWithSupportMutatorId").is("HitBlack")) {
            try out.append(a, traits, "buffs", .{ .kind = "hitBlack", .name = "HitBlack", .value = 1, .sets = out.array(a), .own = false, .radius = null, .everywhere = b.value("isGlobal") });
            return true;
        }
    }
    const id = b.text("mutationId") catch return false;
    if (!src.eq(id, "CashUpZone") and !src.has(id, "TempleBonusCash")) return false;
    const cash = try b.behavior("CashIncreaseModel") orelse return false;
    if (cash.truth("increase")) return false;
    try out.append(a, traits, "buffs", .{ .kind = "pop", .name = id, .value = cash.value("multiplier"), .sets = out.array(a), .own = b.value("appliesToOwningTower"), .everywhere = b.value("isGlobal"), .radius = null });
    return true;
}

fn globalBuff(a: Allocator, traits: *Node, base: Text, path: usize, kind: Text, name: Text, value: f32) !void {
    var limits = [3][2]i32{ .{ 0, 5 }, .{ 0, 5 }, .{ 0, 5 } };
    limits[path][0] = 3;
    try out.append(a, traits, "buffs", .{
        .kind = kind,
        .name = name,
        .value = value,
        .bases = .{.{base}},
        .tiers = limits,
        .own = false,
        .everywhere = true,
    });
}

// ObynGlobalSupport.CheckTower (107d840) uses different paths for
// Druids and Skywardens. Only the Druid checks a specific weapon name.
fn obyn(a: Allocator, b: Record, traits: *Node) !void {
    if (b.truth("mmAbilityCooldownMultiplier")) try out.append(a, traits, "buffs", .{
        .kind = "cooldown",
        .name = b.value("mutatorIdCooldownMultiplier"),
        .value = b.value("mmAbilityCooldownMultiplier"),
        .sets = .{4},
        .own = false,
        .everywhere = true,
    });
    if (b.truth("dotjRangeMultiplier")) {
        const n = try b.number("dotjRangeMultiplier");
        const name = try b.text("mutatorIdRange");
        try globalBuff(a, traits, "Druid", 1, "range", name, n);
        try globalBuff(a, traits, "Skywarden", 0, "range", name, n);
    }
    if (b.truth("tornadoAttackCooldownReduction")) {
        const n = try b.number("tornadoAttackCooldownReduction");
        const name = try b.text("mutatorIdTornadoRateMultiplier");
        try globalBuff(a, traits, "Druid", 0, "tornadoRate", name, n);
        for (0..2) |path| try globalBuff(a, traits, "Skywarden", path, "rate", name, n);
    }
    if (b.truth("dotsProjectileRadius")) {
        const n = try b.number("dotsProjectileRadius") - 1;
        const name = try b.text("mutatorIdProjectileRadius");
        try globalBuff(a, traits, "Druid", 0, "radius", name, n);
        try globalBuff(a, traits, "Skywarden", 1, "radius", name, n);
    }
}

pub fn apply(c: *const Compiler, t: Record, b: Record, traits: *Node) !bool {
    const a = c.a;
    if (t.value("baseId").is("Silas") and try @import("frost.zig").support(c, b, traits)) return true;
    if (t.value("baseId").is("Rosalia") and b.any(&.{ "PierceSupportModel", "DiscountZoneModel", "MoveSpeedSupportModel", "BuffTowerSellValueInRadiusModel" }))
        return workshop(a, t, b, traits);
    if (!b.truth("onlyAffectParagon") or b.any(&.{ "RateSupportModel", "VisibilitySupportModel" })) {
        for (support) |pair| if (b.is(pair[0])) return general(a, t, b, traits, pair[1]);
    }
    if (b.is("ObynGlobalSupportModel")) {
        if (b.truth("dotsMoabDamage")) return false;
        try obyn(a, b, traits);
        return true;
    }
    if (b.is("DruidOfWrathBuffModel")) {
        try globalBuff(a, traits, "Druid", 2, "wrathStart", b.kind(), try b.number("newPopCount"));
        return true;
    }
    if (b.is("ColdChainBuffModel")) {
        // ColdChainBuffMutator.Mutate (155c620) replaces the type
        // filter while preserving the freeze condition and damage.
        try out.append(a, traits, "buffs", .{
            .kind = "coldChain",
            .name = b.kind(),
            .value = 0,
            .bases = .{.{"Skywarden"}},
            .tiers = .{ .{ 0, 5 }, .{ 0, 5 }, .{ 3, 5 } },
            .own = false,
            .everywhere = true,
            .modifier = .{
                .tags = try b.values("bloonTypes"),
                .matchId = true,
                .exact = true,
                .mustIncludeAllTags = false,
                .ignoreTag = false,
                .applyOverMaxDamage = false,
                .damageMultiplier = 1,
                .damageAddative = 0,
            },
        });
        return true;
    }
    if (b.is("EziliSupportModel")) {
        // EziliSupport.FilterTower (1050a70) targets Wizards globally.
        try out.append(a, traits, "buffs", .{
            .kind = "necroPierce",
            .name = b.kind(),
            .bases = .{.{"WizardMonkey"}},
            .own = false,
            .value = b.value("necroPierceMultiplier"),
            .everywhere = true,
        });
        return true;
    }
    if (b.is("BananaCashIncreaseSupportModel") and b.truth("useTiers")) {
        const filter = try b.find("filters", "FilterInBaseTowerIdModel") orelse return false;
        var limits: [3][2]i32 = undefined;
        for ([_]Text{ "firstPathTier", "secondPathTier", "thirdPathTier" }, &limits) |key, *pair| pair.* = .{ @max(0, try b.int(key)), 5 };
        try out.append(a, traits, "buffs", .{
            .kind = "bankIncome",
            .name = b.value("mutatorId"),
            .value = b.value("multiplier"),
            .sets = out.array(a),
            .own = false,
            .bases = .{try filter.values("baseIds")},
            .tiers = limits,
            .radius = null,
            .everywhere = b.value("isGlobal"),
        });
    } else if (b.is("PoplustSupportModel")) {
        try out.put(a, traits, "allies", .{ .kind = "poplust", .limit = b.value("maxStacks"), .ids = .{t.value("baseId")}, .rate = b.value("ratePercentIncrease"), .pierce = b.value("piercePercentIncrease") });
    } else if (b.is("SupportShinobiTacticsModel")) {
        const q = try b.only("filters") orelse return false;
        if (!q.is("FilterInBaseTowerIdModel")) return false;
        try out.put(a, traits, "allies", .{ .kind = "shinobi", .limit = b.value("maxStacks"), .rate = b.value("multiplier"), .ids = try q.values("baseIds") });
    } else if (b.is("SupportStackingRangeModel") and b.truth("isGlobalRange")) {
        return stack(a, b, traits);
    } else if (b.is("PyrotechnicsSupportModel")) {
        // PyrotechnicsSupportFilter.FilterTowerModel (e1e330).
        const factor = try b.number("percentIncrease");
        for ([_]Text{ "MortarMonkey", "WizardMonkey", "TackShooter" }, [_]usize{ 2, 1, 0 }, [_]i32{ 3, 3, 4 }) |base, path, tier| {
            var limits = [3][2]i32{ .{ 0, 5 }, .{ 0, 5 }, .{ 0, 5 } };
            limits[path][0] = tier;
            for ([_]Text{ "rate", "radius" }, [_]f32{ 1 - factor, factor }) |kind, value| {
                try out.append(a, traits, "buffs", .{
                    .kind = kind,
                    .name = try std.mem.concat(a, u8, &.{ b.kind(), kind }),
                    .value = value,
                    .sets = out.array(a),
                    .bases = .{.{base}},
                    .tiers = limits,
                    .own = false,
                    .radius = null,
                    .everywhere = b.value("isGlobal"),
                });
            }
        }
    } else if (b.is("RateSupportBombExpertModel")) {
        for ([_]Text{ "range", "pierceScale" }, [_]f32{ try b.number("rangeMultiplier"), 1 + try b.number("pierceMultiplier") }) |kind, value| {
            try out.append(a, traits, "buffs", .{
                .kind = kind,
                .value = value,
                .name = try std.mem.concat(a, u8, &.{ b.kind(), kind }),
                .bases = .{.{ "BombShooter", "MortarMonkey" }},
                .sets = out.array(a),
                .own = false,
                .radius = null,
                .everywhere = b.value("isGlobal"),
            });
        }
    } else if (b.is("ProjectileRadiusSupportModel")) {
        try out.append(a, traits, "buffs", .{
            .kind = "radius",
            .name = b.value("mutatorId"),
            .value = try b.number("multiplier") - 1,
            .sets = out.array(a),
            .own = b.value("appliesToOwningTower"),
            .bases = .{try b.values("filterTowers")},
            .radius = null,
            .everywhere = b.value("isGlobal"),
        });
    } else if (b.is("AddBehaviorToBloonInZoneModel") and (b.value("mutationId").is("BlackResist") or b.value("mutationId").is("WhiteResist"))) {
        const resist = try b.behavior("IgnoreDmgImmunityModel") orelse return false;
        try out.put(a, traits, "resistance", .{ .mask = resist.value("removeBloonProperties"), .chance = resist.value("chance") });
    } else if (b.is("AddBehaviorToTowerSupportModel") and !b.truth("filters")) {
        return nested(a, b, traits);
    } else return false;
    return true;
}

fn workshop(a: Allocator, t: Record, support_model: Record, traits: *Node) !bool {
    if (!support_model.is("PierceSupportModel")) return true;
    const discount = try t.behavior("DiscountZoneModel");
    const speed = try t.behavior("MoveSpeedSupportModel");
    const stacks = try t.behavior("BuffTowerSellValueInRadiusModel");
    const base = try support_model.find("filters", "FilterInBaseTowerIdModel") orelse return false;
    var rules = out.array(a);
    var it = try support_model.children("filters");
    while (try it.next()) |f| {
        if (f.is("FilterInBaseTowerIdModel")) continue;
        if (!f.truth("forTowerIds")) return false;
        var ids = out.array(a);
        var names = std.mem.splitScalar(u8, try f.text("forTowerIds"), ',');
        while (names.next()) |name| try out.add(a, &ids, name);
        if (f.is("FilterInTowerTiersModel")) {
            try out.add(a, &rules, .{ .bases = ids, .tiers = try tiers(f) });
        } else if (f.is("FilterHighestTowerTierModel")) {
            try out.add(a, &rules, .{ .bases = ids, .highest = .{ f.value("minTier"), f.value("maxTier") } });
        } else return false;
    }
    try out.put(a, traits, "workshop", .{
        .rules = rules,
        .bases = try base.values("baseIds"),
        .discount = if (discount) |b| b.value("discountMultiplier") else Value{ .int = 0 },
        .speed = if (speed) |b| b.value("multiplier") else Value{ .int = 0 },
        .pierce = support_model.value("pierce"),
        .stacks = if (stacks) |q| .{
            .threshold = q.value("threshold"),
            .cap = q.value("maxStacks"),
            .rate = q.value("attackSpeedBoostMult"),
            .speed = q.value("moveSpeedBoostMult"),
            .discount = q.value("t5DiscountPerStack"),
        } else null,
    });
    return true;
}
