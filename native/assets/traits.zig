//! Tower-level effects and support. Keep unmatched behavior types visible.
const std = @import("std");
const graph = @import("graph.zig");
const out = @import("output.zig");
const src = @import("source.zig");
const Compiler = @import("compiler.zig").Compiler;
const Record = graph.Record;
const Node = out.Node;
const Text = out.Text;
const less = @import("../ingest/digest.zig").less;
const Features = struct { traits: Node, remaining: []const Text };

fn presentation(b: Record) bool {
    if (b.has("weapons") or b.any(&.{ "TowerRadiusModel", "RectangleFootprintModel", "ShowCashIconInsteadModel", "HeroModel", "AdoraTransformSoundModel", "SubmergeEffectModel", "DruidVengeanceEffectModel", "BuffIconPerTowerInRangeModel", "TranceTotemSpawnerModel", "MonkeyTempleModel" })) return true;
    for ([_]Text{ "CreateEffect", "CreateSound", "Display", "PlayAnimation", "LinkDisplay", "DrawSubtower", "CanBuffIndicator", "ChurchillBaseRotation", "TempleTowerMutatorGroup" }) |prefix| {
        if (src.has(b.kind(), prefix)) return true;
    }
    return false;
}

pub fn describe(c: *const Compiler, t: Record, extra: ?graph.Children) !Features {
    const a = c.a;
    var traits = try out.node(a, .{ .buffs = out.array(a), .discounts = out.array(a), .zones = out.array(a), .category = t.value("towerSet") });
    if (t.value("baseId").is("BananaFarm") and !t.truth("isSubTower")) try out.put(a, &traits, "farm", try @import("income.zig").farm(c, t));
    var commerce = out.object();
    var land = false;
    var water = false;
    for (try t.values("areaTypes")) |area| {
        if (try area.integer() == 1) water = true;
        if (try area.integer() == 2) land = true;
    }
    if (t.value("baseId").is("MonkeyAce") or water and !land) try out.put(a, &commerce, "naval", "always") else if (water) try out.put(a, &commerce, "naval", "water");
    if (t.truth("sellbackModifierAdd")) try out.put(a, &commerce, "sell", t.value("sellbackModifierAdd"));
    if (@import("pro_powers.zig").bot(t)) try out.put(a, &traits, "tech", try @import("pro_powers.zig").tech(a, t));
    if (t.value("baseId").is("BananaFarmerPro")) try out.put(a, &traits, "farmer", try @import("pro_powers.zig").farmer(a, t));
    var unknown: std.ArrayList(Text) = .empty;
    var it = extra orelse try t.list();
    while (try it.next()) |b| {
        // The power inventory owns direct TechBot controls, platform sale and totem expiry.
        if (b.is("PowerProTowerModel")) continue;
        if (t.value("baseId").is("SuperMonkeyBeacon") and b.is("AbilityModel")) {
            if (try b.behavior("ActivateAttackModel")) |act| {
                var attacks = try act.children("attacks");
                while (try attacks.next()) |attack| {
                    var weapons = try attack.children("weapons");
                    while (try weapons.next()) |w| if (try w.behavior("DamageUpPerAbilityActivateModel")) |counter| {
                        try out.put(a, &traits, "beacon", .{ .per_cast = counter.value("percentPerAbility"), .max = counter.value("activationMax") });
                    };
                }
            }
        }
        if ((t.value("baseId").is("PortableLakePro") or @import("pro_powers.zig").bot(t)) and b.is("IgnoreAllMutatorsTowerModel")) {
            try out.put(a, &traits, "ignoreMutators", true);
            continue;
        }
        if (t.value("baseId").is("BananaFarmerPro") and (b.any(&.{ "BananaFarmerCamoBananasModel", "BananaFarmerRegrowBananasModel", "MonkeyBankerModel" }) or (b.is("CollectCashZoneModel") and b.truth("onlyAttractsCamo")))) continue;
        if (t.value("baseId").is("PortableLakePro") and b.any(&.{ "MakeshiftAreaRangeSupportModel", "MakeshiftAreaFootprintSupportModel", "MakeshiftAreaAcidicMixtureSupportModel", "AcidicMixtureCheckModel", "MakeshiftAreaTowerDisplayModel" })) continue;
        if (@import("pro_powers.zig").bot(t) and b.any(&.{ "TechAmbushBotSpawnerModel", "TechBotTriggerToggleModel" })) continue;
        if (@import("pro_powers.zig").bot(t) and
            (b.is("IgnoreAllMutatorsTowerModel") or (b.is("AbilityModel") and
                (b.value("modelName").is("LinkAbility") or b.value("modelName").is("UnlinkAbility") or b.value("modelName").is("AmbushTechAbility"))))) continue;
        if (t.value("baseId").is("EnergisingTotem") and b.any(&.{ "EnergisingTotemBehaviorModel", "EnergisingTotemAnimStateModel", "MutationImunityTowerModel" })) continue;
        if ((t.value("baseId").is("PortableLake") or t.value("baseId").is("Pontoon")) and b.any(&.{ "IgnoreTowersBlockerModel", "SellStackedTowersModel" })) continue;
        if (presentation(b) or b.any(&.{ "SyphonModel", "SniperAmmoSwapTowerBehaviorModel", "LoadAlchemistBrewInfoModel", "DartlingMaintainLastPosModel", "BloonscrapperDisplayBehaviorModel", "ZephyrSenseToggleModel", "PointLineEffectModel" })) continue;
        if (t.truth("isParagon")) {
            if (b.is("IncreaseAttackSpeedWhileAttackingModel")) {
                try out.put(a, &traits, "streak", .{
                    .maximum = b.value("maxStacks"),
                    .increase = b.value("increasePerAttack"),
                    .reset = b.value("maxTimeInFramesWithoutAttacking"),
                });
                continue;
            }
            if (b.is("RoundBasedAttackSpeedModel")) {
                try out.put(a, &traits, "roundRate", .{
                    .minimum = b.value("maxWeaponAttackSpeed"),
                    .increase = b.value("bonusAttackSpeedPerRoundPercent"),
                });
                continue;
            }
            if (b.is("MagusPerfectusGraveyardStateManagerModel")) {
                try out.put(a, &traits, "magus", .{
                    .capacity = b.value("maxManaStoredInGraveyard"),
                    .threshold = b.value("rateBonusThreshold"),
                    .rate = b.value("rateMultplierAmount"),
                });
                continue;
            }
            if (b.is("TowerCreateParagonTowerModel") and t.value("baseId").is("WizardMonkey")) {
                // The five display tiers share a single set of weapons.
                var children = try b.children("towerModels");
                const phoenix = try children.next() orelse return error.MissingPhoenix;
                try out.put(a, &traits, "permanent", try @import("air.zig").deploy(c, phoenix));
                continue;
            }
            if (b.is("ParagonTowerModel")) {
                try out.put(a, &traits, "paragonDelay", try b.frames("inactiveDuration"));
                continue;
            }
            if (b.any(&.{ "ParagonAssetSwapModel", "ParagonAssetSwapPerDegreeModel", "MultiHookManagerModel" })) continue;
        }
        if (t.value("baseId").is("Geraldo")) {
            if (b.is("AddSoundToShopMenuModel")) continue;
            if (b.is("RestockGeraldoInventoryOnUpgradeModel")) {
                try out.put(a, &traits, "restock", true);
                continue;
            }
            if (b.is("SyncTargetPriorityWithSubTowersModel")) {
                try out.put(a, &traits, "syncPriority", true);
                continue;
            }
        }
        if (t.value("baseId").is("Corvus")) {
            if (b.is("TowerCreateTowerModel")) {
                try out.put(a, &traits, "corvus", try @import("corvus.zig").book(c, t, b));
                continue;
            }
            if (b.has("spellType") or b.any(&.{
                "AddSoundToShopMenuModel", "SpiritualWillModel", "SpiritTowerSupportModel",
                "AttunementModel",         "BalanceModel",       "LinkProjectileRadiusToTowerRangeModel",
            })) continue;
        }
        if (b.is("HealLeakOverTimeModel")) {
            try out.put(a, &traits, "heal", .{
                .interval = b.value("tickLengthFrames"),
                .amount = b.value("healthPerTick"),
                .cap = b.value("maxHealthRecovered"),
            });
            continue;
        }
        if (b.is("BuffBlowbackZoneModel") and try b.number("range") >= 500) {
            try out.put(a, &traits, "blowback", b.value("multiplier"));
            continue;
        }
        if (b.is("DroneSupportModel") and t.value("baseId").is("Etienne")) {
            try out.put(a, &traits, "drones", try @import("drones.zig").fleet(c, b, 0, 0));
            continue;
        }
        // Etienne has no parent (10e3260). The UAV (1047ec0) is
        // represented by the level's visibility support, replaced at 20.
        if (t.value("baseId").is("Etienne") and (b.is("TowerExpireOnParentUpgradedModel") or
            b.is("DestroyChildTowersOnUpgradeModel") and b.value("towerId").is("UAV"))) continue;
        if (b.is("HexManagerModel") and (try b.require("hex")).is("HexModel")) continue;
        if (t.value("baseId").is("BeastHandler") and b.any(&.{ "SyncTargetPriorityWithSubTowersModel", "BeastHandlerUpgradeLockModel" })) continue;
        if (try @import("zones.zig").apply(a, t, b, &traits) or try @import("special.zig").apply(c, t, b, &traits)) continue;
        if (try @import("income.zig").apply(c, t, b, &traits, &commerce) or try @import("buffs.zig").apply(c, t, b, &traits)) continue;
        if (b.is("BeastHandlerLeashModel") and try @import("pets.zig").apply(c, t, b, &traits)) continue;
        if (b.is("AbilityModel")) {
            const spec = try @import("abilities.zig").describe(c, t, b);
            for (try spec.items("effects")) |eff| if (eff.get("kind").is("totem")) {
                try out.put(a, &traits, "totem", eff);
            };
            try out.append(a, &traits, "abilities", spec);
            if (!spec.get("missing").nonempty() and spec.get("effects").nonempty()) continue;
        }
        if (b.is("AirUnitModel")) {
            const spec = try @import("air.zig").motion(a, t, b);
            if (spec.exists()) {
                try out.put(a, &traits, "air", spec);
                continue;
            }
        }
        if (!@import("behaviors.zig").member(unknown.items, b.kind())) try unknown.append(a, b.kind());
    }
    if (t.value("baseId").is("DanDMonke") and traits.has("abilities")) {
        var list = try t.list();
        while (try list.next()) |ab| {
            if (!ab.is("AbilityModel")) continue;
            const morph = try ab.behavior("MorphTowerModel") orelse continue;
            if (try morph.child("towerModel")) |other| try out.put(a, &traits, "form", other.name());
            for (try morph.values("LinkedAbilityCooldowns")) |link| {
                const pair = try link.pair();
                for (try out.rows(&traits, "abilities")) |*row| {
                    if (row.get("name").is(try pair[0].text())) try out.put(a, row, "counterpart", pair[1]);
                }
            }
        }
    }
    if (t.value("baseId").is("Desperado")) {
        var attacks = try t.list();
        while (try attacks.next()) |attack| {
            if (!attack.has("weapons")) continue;
            var actions = try attack.list();
            while (try actions.next()) |q| if (q.truth("canTargetMarked")) try out.put(a, &traits, "markPriority", true);
        }
    }
    if (commerce.nonempty()) try out.put(a, &traits, "commerce", commerce);
    std.mem.sortUnstable(Text, unknown.items, {}, less);
    return .{ .traits = traits, .remaining = unknown.items };
}
