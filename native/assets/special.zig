//! Effects with dedicated runtime state.
const std = @import("std");
const graph = @import("graph.zig");
const out = @import("output.zig");
const Compiler = @import("compiler.zig").Compiler;
const Record = graph.Record;
const Node = out.Node;
const Text = out.Text;
const Allocator = std.mem.Allocator;

fn sky(a: Allocator, b: Record, traits: *Node) !bool {
    const key = b.kind();
    if (!@import("behaviors.zig").member(&.{ "ToggleFocusStanceModel", "StatePoppedBasedPierceModel", "WintersMercyTowerBuffModel", "TowerRangeDamageBuffModel", "CamoBlockZoneModel", "LightningRodManagerModel" }, key)) return false;
    if (b.is("ToggleFocusStanceModel") and b.truth("swapWeapon")) try out.put(a, traits, "weaponSwap", try b.values("weaponSwapsIds"));
    if (!traits.has("sky")) try out.put(a, traits, "sky", out.object());
    const info = try out.field(traits, "sky");
    if (b.is("ToggleFocusStanceModel")) {
        try out.put(a, info, "focus", .{ .range = b.value("rangeMultiplier"), .rate = b.value("rateMultiplier"), .lifetime = b.value("projectilelifespanMultiplier") });
    } else if (b.is("StatePoppedBasedPierceModel")) {
        try out.put(a, info, "pierce", .{
            .states = try b.values("bloonStates"),
            .duration = try b.frames("buffDuration"),
            .factor = b.value("pierceMultiplier"),
            .add = b.value("pierceAdditive"),
            .cap = b.value("pierceCap"),
        });
    } else if (b.is("WintersMercyTowerBuffModel")) {
        try out.put(a, info, "winter", .{
            .damage = b.value("bloonInRangeDamageBuff"),
            .count = b.value("buffPerBloonAmount"),
            .cap = b.value("maxDamageBonus"),
            .duration = try b.frames("destroyFrozenBuffDuration"),
        });
    } else if (b.is("TowerRangeDamageBuffModel")) {
        try out.put(a, info, "range", .{ .base = b.value("baseRange"), .step = b.value("bonusTierRange"), .damage = b.value("bonusAmount"), .cap = b.value("damageCap") });
    } else try out.put(a, info, if (b.is("CamoBlockZoneModel")) "camo" else "rods", true);
    return true;
}

fn forest(a: Allocator, b: Record) !Node {
    var areas = out.array(a);
    const spikes = b.is("SpikeParagonDamageZoneModel");
    const fields: []const Text = if (spikes) &.{"damageOverTimeZoneModel"} else &.{ "damageOverTimeZoneModelFar", "damageOverTimeZoneModelMiddle", "damageOverTimeZoneModelClose" };
    const radii = [_]Text{ "circleRadius", "middleRange", "closeRange" };
    for (fields, radii[0..fields.len]) |key, radius| {
        const zone = try b.require(key);
        const d = try zone.require("behaviorModel");
        if (!d.is("DamageOverTimeCustomModel")) return .{};
        var modifiers = out.array(a);
        var scaling = out.array(a);
        var it = try d.children("damageModifierModels");
        while (try it.next()) |m| {
            if (m.is("DamageModifierForCashAmountModel")) {
                try out.add(a, &scaling, .{ m.value("cashThreshold"), m.value("stackId"), m.value("damageMultiplier"), m.value("damageAdditive") });
            } else if (m.is("DamageModifierForTagModel")) {
                try out.add(a, &modifiers, try @import("filters.zig").modifier(a, m));
            } else return .{};
        }
        if (d.truth("additive") or try d.number("multiplier") != 1) try out.add(a, &modifiers, .{
            .tags = try d.values("bloonTagsList"),
            .mustIncludeAllTags = false,
            .ignoreTag = false,
            .damageMultiplier = d.value("multiplier"),
            .damageAddative = d.value("additive"),
            .applyOverMaxDamage = false,
        });
        const dot = try out.node(a, .{
            .damage = @as(i32, @intFromFloat(try d.number("damage"))),
            .interval = try d.frames("interval"),
            .delay = try d.frames("initialDelay"),
            .immediate = d.value("triggerImmediate"),
            .immune = d.value("immuneBloonProperties"),
            .distribute = d.value("distributeToChildren"),
            .modifiers = modifiers,
            .cashScale = scaling,
        });
        const id = if (zone.truth("mutatorId")) try zone.text("mutatorId") else "SpiritOfTheForestMedium";
        const effect = try out.node(a, .{ .kind = "AddBehaviorToBloonModel", .id = id, .frames = std.math.maxInt(i32), .layers = 0, .retain = true, .dot = dot, .noRefresh = true });
        try out.add(a, &areas, .{ .radius = b.value(radius), .on_screen = zone.value("onlyAffectOnscreen"), .effect = effect });
    }
    return out.node(a, .{ .limit = b.value("circleRadius"), .growth = b.value("amountPerFrame"), .step = b.value("generateRadius"), .offset = b.value("offsetMax"), .areas = areas });
}

fn scrapper(c: *const Compiler, t: Record, b: Record) !Node {
    const shot = try c.projectile(try b.require("shredHitProjectileModel"), 0);
    const display = try t.behavior("BloonscrapperDisplayBehaviorModel");
    const eject = try b.require("ejectWindModel");
    return out.node(c.a, .{
        .wind = .{
            .low = eject.value("distanceMin"),
            .high = eject.value("distanceMax"),
            .speed = eject.value("speedMultiplier"),
            .tags = try eject.values("distanceScaleForTagsTagsList"),
            .scale = eject.value("distanceScaleForTags"),
        },
        .hit = .{
            .projectile = shot.get("projectile"),
            .hitPierce = shot.get("pierce"),
            .damage = shot.get("damage"),
            .immune = shot.get("immune"),
            .distribute = shot.get("distribute"),
            .interval = @max(1, try b.frames("shredRate")),
            .delay = 0,
            .immediate = false,
            .modifiers = shot.get("modifiers"),
        },
        .limit = try b.frames("maxShredTime"),
        .hits = b.value("shredBloonHits"),
        .speed = b.value("suctionSpeed"),
        .capacity = b.value("maxCapacity"),
        .moabLimit = b.value("moabLimit"),
        .blocks = b.value("moabsBlockBloons"),
        .damageCap = b.value("maxMoabDamage"),
        .displacement = b.value("moabDistanceMultiplier"),
        .spread = if (display) |d| d.value("randomSpread") else .none,
        .storage = b.value("isScrapMode"),
        .maxScrap = try b.number("maxCapacity") * (1 + try b.number("overfillPercentage") / 100),
        .decay = try b.number("overfillDecayPerSecond") * @as(f32, 1.0 / 60.0),
        .deposit = b.value("depositAmount"),
        .scrapPerDeposit = b.value("scrapPerDeposit"),
        .conversion = b.value("scrapToCashValue"),
        .cashMultiplier = b.value("cashMultiplier"),
        .roundEnd = b.value("scrapToCashOnRoundEnd"),
        .offset = if (display) |d| try out.node(c.a, d.value("bloonSuctionOffset")) else try out.node(c.a, [3]i32{ 0, 0, 0 }),
    });
}

pub fn apply(c: *const Compiler, t: Record, b: Record, traits: *Node) !bool {
    const a = c.a;
    const base = t.value("baseId");
    if (b.is("TowerCreateTowerModel") and b.truth("isAirBasedTower") and base.is("WizardMonkey")) {
        try out.put(a, traits, "permanent", try @import("air.zig").deploy(c, try b.require("towerModel")));
    } else if (b.is("ComancheDefenceModel")) {
        try out.put(a, traits, "reinforcements", .{
            .unit = try @import("air.zig").deploy(c, try b.require("towerModel")),
            .count = b.value("reinforcementCount"),
            .duration = b.value("durationFrames"),
            .cooldown = b.value("cooldownFrames"),
            .immediate = b.value("immediate"),
        });
    } else if (b.is("SyncTargetPriorityWithSubTowersModel") and (base.is("WizardMonkey") or base.is("HeliPilot") or base.is("MonkeyBuccaneer") or base.is("Adora"))) {
        try out.put(a, traits, "syncPriority", true);
    } else if (b.is("AdoraSunGodTransformationModel")) {
        try out.put(a, traits, "ascension", .{
            .pierce = b.value("pierceBonus"),
            .damage = b.value("damageBonus"),
            .orb_damage = b.value("ballOfLightDamageBonus"),
            .orb_pierce = b.value("ballOfLightPierceBonus"),
            .delay = try b.frames("weaponDelay"),
        });
    } else if (b.is("OverrideCamoDetectionModel") and b.truth("detectCamo")) {
        try out.put(a, traits, "detectCamo", true);
    } else if (b.is("RemoveMutatorOnUpgradeModel") and (b.value("mutatorId").is("") or b.value("mutatorId").is("Turbo"))) {
        if (b.truth("mutatorId")) try out.put(a, traits, "clearTurbo", try b.values("paths"));
    } else if (b.is("CollectCreatedProjectileModel") and (b.value("projectileId").is("Full") or b.value("projectileId").is("Collidable"))) {
        try out.put(a, traits, "collectTrap", true);
    } else if (b.is("PreEmptiveStrikeLauncherModel")) {
        const e = try b.require("emissionModel");
        if (!e.is("InstantDamageEmissionModel")) return false;
        var p = try c.projectile(try b.require("projectileModel"), 0);
        try out.put(a, &p, "emission", e.kind());
        const shot = try @import("projectile.zig").resolve(a, p, 0);
        if (!out.truth(shot.get("atTarget"))) return false;
        try out.put(a, traits, "preemptive", shot);
    } else if (b.is("BountyHunterZoneModel") and b.truth("isGlobal")) {
        try out.put(a, traits, "markPriority", true);
    } else if (b.is("OrbitModel")) {
        const display = try b.require("projectile");
        if (display.truth("canCollideWithBloons")) return false;
        var it = try display.list();
        while (try it.next()) |q| {
            if (!q.any(&.{ "AgeModel", "DisplayModel", "RotateModel", "ProjectileFilterModel", "DontDestroyOnContinueModel", "CantBeReflectedModel" })) return false;
        }
    } else if (b.is("VigilanteTowerBehaviorModel")) {
        try out.put(a, traits, "vigilante", .{
            .duration = b.value("loseLifeBuffDurationFrames"),
            .cooldown = b.value("loseLifeBuffCooldownFrames"),
            .scale = b.value("abilityCooldownScale"),
            .range = b.value("loseLifeRangeBuff"),
            .rate = b.value("loseLifeAttackSpeedBuff"),
            .value = b.value("bloonLeakValueModifier"),
            .highest = if (b.truth("oneHealthHighestBloon")) b.value("oneHealthHighestBloon") else null,
        });
    } else if (b.is("ActivateAbilityAfterIntervalModel")) {
        const q = try b.require("abilityModel");
        var it = try t.list();
        while (try it.next()) |x| if (x.is("AbilityModel") and std.mem.eql(u8, x.name(), q.name())) return true;
        return false;
    } else if (b.is("NecromancerZoneModel")) {
        try out.put(a, traits, "grave", true);
    } else if (b.is("PrinceOfDarknessZombieBuffModel") and b.truth("isGlobalRange")) {
        try out.put(a, traits, "zombies", .{ b.value("damageIncrease"), b.value("distanceMultiplier") });
    } else if (b.is("SwitchTargetSupplierOnUpgradeModel")) {
        try out.put(a, traits, "targetOnUpgrade", b.value("targetSupplierName"));
    } else if (b.is("ObynBuffModel")) {
        try out.put(a, traits, "obyn", .{
            .trees = b.value("wallOfTreesCapacityMult"),
            .cooldown = b.value("wallOfTreesCooldownMult"),
            .radius = b.value("totemSpawnRadiusMult"),
            .rate = b.value("totemSpawnCooldownMult"),
            .damage = b.value("mainAttackDamageMult"),
            .brambles = b.value("brambleDamageMult"),
        });
    } else if (b.is("MonkeySubParagonSupportModel")) {
        try out.put(a, traits, "nautical", .{
            .damage = b.value("subBonusDamageMultiplier"),
            .pierce = b.value("subBonusPierceMultiplier"),
            .heroDamage = b.value("heroBonusDamageMultiplier"),
            .heroPierce = b.value("heroBonusPierceMultiplier"),
            .heroRate = b.value("heroRateMultiplier"),
            .heroXp = b.value("heroXpMultiplier"),
        });
    } else if (b.is("SubmergeModel")) {
        try out.put(a, traits, "submerge", .{ .local = try b.number("abilityCooldownSpeedScale") - 1, .globalScale = try b.number("abilityCooldownSpeedScaleGlobal") - 1, .xp = b.value("heroXpScale"), .paragon = try b.fallback("abilityCooldownSpeedScaleParagon", .{ .int = 1 }).number() - 1 });
    } else if (b.is("BloonscrapperModel")) {
        try out.put(a, traits, "scrapper", try scrapper(c, t, b));
    } else if (b.is("RotateToDefaultPositionTowerModel") and !b.truth("rotation")) {
        try out.put(a, traits, "resetAngle", b.value("onlyOnReachingTier"));
    } else if (b.is("DamageBasedAttackSpeedModel")) {
        try out.put(a, traits, "momentum", .{
            .threshold = b.value("damageThreshold"),
            .increase = b.value("increasePerThreshold"),
            .limit = b.value("maxStacks"),
            .timeout = b.value("maxTimeInFramesWithoutDamage"),
            .cap = b.value("damageCap"),
        });
    } else if (b.is("SpiritOfTheForestModel") or b.is("SpikeParagonDamageZoneModel")) {
        const areas = try forest(a, b);
        if (!areas.exists()) return false;
        try out.put(a, traits, "forest", areas);
    } else if (b.is("StartOfRoundRateBuffModel")) {
        try out.put(a, traits, "openingRate", .{ .factor = b.value("modifier"), .duration = @import("income.zig").nearest(try b.number("duration")) });
    } else if (b.is("RemovePermaBrewModel")) {
        try out.put(a, traits, "removePermanentBrew", true);
    } else return sky(a, b, traits);
    return true;
}
