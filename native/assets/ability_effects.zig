//! Ability behavior payloads. Unknown or filtered variants remain unresolved
//! and the parent ability records the exact class that prevented activation.
const std = @import("std");
const src = @import("source.zig");
const out = @import("output.zig");
const graph = @import("graph.zig");
const active = @import("active.zig");
const frames = active.frames;
const filter = @import("filters.zig");
const Compiler = @import("compiler.zig").Compiler;
const Record = graph.Record;
const Text = out.Text;
const Node = out.Node;
const Allocator = std.mem.Allocator;

pub fn shot(c: *const Compiler, b: Record, key: Text) !Node {
    var raw = try c.projectile(try b.require(key), 0);
    try out.put(c.a, &raw, "emission", "SingleEmissionModel");
    return @import("projectile.zig").resolve(c.a, raw, 0);
}

fn localZone(a: Allocator, b: Record) !Node {
    if (!b.truth("useTowerRange") or b.truth("filters")) return .{};
    var buff = out.object();
    if (b.is("ActivateTowerDamageSupportZoneModel")) {
        try out.extend(a, &buff, .{ .kind = "damage", .value = b.value("damageIncrease") });
    } else if (b.is("ActivateRicochetSupportZoneModel")) {
        try out.extend(a, &buff, .{ .kind = "ricochet", .value = 0, .bounce = .{
            .distance = b.value("distance"),
            .minimum = b.value("minDistance"),
            .limit = b.value("maxBounces"),
            .nearest = b.value("targetType").is("Close"),
            .delay = try frames(b, "delay"),
            .expire = b.value("expireIfNoTargetFound"),
        } });
    } else if (b.is("ActivateDamageBypassSupportZoneModel")) {
        if (!b.value("properties").is("Frozen")) return .{};
        try out.extend(a, &buff, .{ .kind = "removeImmune", .value = 16 });
    } else try out.extend(a, &buff, .{ .kind = "velocity", .value = b.value("speedIncrease") });
    return out.node(a, .{
        .kind = "zone",
        .duration = try frames(b, "lifespan"),
        .name = b.value("mutatorId"),
        .base = out.array(a),
        .tiers = out.array(a),
        .local = true,
        .own = b.value("canEffectThisTower"),
        .buff = buff,
    });
}

fn supportZone(a: Allocator, b: Record) !Node {
    const local = b.truth("useTowerRange");
    if (local and !b.truth("oneShotInRange") or !local and try b.number("range") < 400) return .{};
    var base = out.array(a);
    var tiers = out.array(a);
    var filters = try b.children("filters");
    while (try filters.next()) |rule| {
        if (rule.is("FilterInBaseTowerIdModel")) base = try out.node(a, try rule.values("baseIds")) else if (rule.is("FilterInTowerTiersModel")) tiers = try out.node(a, try @import("buffs.zig").tiers(rule)) else return .{};
    }
    // RateMutator.Mutate (1153840) scales the reload interval directly.
    const buff = if (b.is("ActivateRateSupportZoneModel"))
        try out.node(a, .{ .kind = "rate", .value = b.value("rateModifier") })
    else if (b.is("ActivateRangeSupportZoneModel"))
        try out.node(a, .{ .kind = "rangeAdd", .value = b.value("additive") })
    else
        try out.node(a, .{ .kind = "damageModifier", .value = try filter.modifier(a, try b.require("damageModifierModel")) });
    return out.node(a, .{
        .kind = "zone",
        .duration = try frames(b, "lifespan"),
        .name = b.value("mutatorId"),
        .base = base,
        .tiers = tiers,
        .buff = buff,
        .local = local,
        .own = !local or b.truth("canEffectThisTower") or b.truth("canAffectThisTower"),
    });
}

fn immunity(raw: Text) !u32 {
    var result: u32 = 0;
    var it = std.mem.splitScalar(u8, raw, ',');
    while (it.next()) |part| {
        const tag = src.trim(part);
        if (tag.len == 0) continue;
        for ([_]Text{ "Lead", "Black", "White", "Purple", "Frozen", "Glass" }, [_]u32{ 1, 2, 4, 8, 16, 64 }) |name, mask| {
            if (src.eq(tag, name)) {
                result |= mask;
                break;
            }
        } else return error.UnknownImmunity;
    }
    return result;
}

fn naval(a: Allocator, b: Record) !Node {
    const rule = try b.only("filters") orelse return .{};
    if (!rule.is("FilterTowerByPlaceableAreaModel")) return .{};
    const areas = try rule.values("areaTypes");
    if (areas.len != 1 or try areas[0].integer() != 1) return .{};
    const buff = if (b.is("ActivateVisibilitySupportZoneModel"))
        try out.node(a, .{ .kind = "visibility", .value = 1 })
    else if (b.is("ActivateRateSupportZoneModel"))
        try out.node(a, .{ .kind = "rate", .value = b.value("rateModifier") })
    else if (b.is("ActivatePierceSupportZoneModel"))
        try out.node(a, .{ .kind = "pierce", .value = b.value("pierceIncrease") })
    else if (b.is("ActivateTowerDamageSupportZoneModel"))
        try out.node(a, .{ .kind = "damage", .value = b.value("damageIncrease") })
    else
        return .{};
    if (!b.truth("useTowerRange") and try b.number("range") < 400) return .{};
    return out.node(a, .{
        .kind = "zone",
        .duration = try frames(b, "lifespan"),
        .name = b.value("mutatorId"),
        .base = out.array(a),
        .tiers = out.array(a),
        .local = b.value("useTowerRange"),
        .own = b.value("canEffectThisTower"),
        .water = true,
        .exclusive = rule.value("exclusive"),
        .normal = b.truth("replaceImmuneBloonProperties"),
        .buff = buff,
    });
}

pub fn barrier(c: *const Compiler, ability: Record) !Node {
    const loss = try ability.behavior("LeakDamageMultiplierModel") orelse return .{};
    const pulse = try ability.behavior("CreateProjectileOnAbilityActivateModel") orelse return .{};
    const emission = try pulse.require("emission");
    if (!emission.is("SingleEmissionAtTrackExitModel")) return .{};
    const cancel = try ability.behavior("AbilityCancelLeakModel");
    if (cancel != null and cancel.?.truth("behaviorToAdd")) return .{};
    const gate = try filter.describe(c.a, loss, .{ .extra = try loss.child("filterModel") });
    if (!gate.exists()) return .{};
    return out.node(c.a, .{
        .kind = "barrier",
        .shot = try shot(c, pulse, "projectile"),
        .offset = emission.value("distanceFromEdge"),
        .chance = pulse.value("chance"),
        .cancel = if (cancel) |q| q.value("durationFrames") else graph.Value{ .int = 0 },
        .duration = loss.value("durationFrames"),
        .reduction = loss.value("multiplier"),
        .filter = gate,
    });
}

pub fn describe(c: *const Compiler, t: Record, b: Record) !Node {
    const a = c.a;
    if (t.value("baseId").is("MonkeyBoostPro")) return @import("pro_powers.zig").boost(a, b);
    if (t.value("baseId").is("TechBotPrime") and b.any(&.{ "ActivateTechBotModel", "TechLinkActivateRadiusModel" })) return out.node(a, .{ .kind = "tech" });
    if (b.is("EmergencyUnlockModel")) return out.node(a, .{
        .kind = "emergency",
        .duration = try frames(b, "duration"),
        .swivel = b.value("swivelSpeedMultiplier"),
    });
    if (b.is("ComortaratedStrikeModel")) return out.node(a, .{ .kind = "comortarated" });
    if (b.is("VineRuptureModel")) {
        const tiers = try t.values("tiers");
        const hard = tiers.len != 0 and try tiers[0].integer() > 0;
        return out.node(a, .{ .kind = "rupture", .interval = try frames(b, "interval"), .shot = try shot(c, b, if (hard) "projectileModelHardThorns" else "projectileModel") });
    }
    if (b.is("SpikeaggedonModel")) {
        const carrier = try b.require("projectileModel");
        const travel = try carrier.behavior("TravelAlongPathModel") orelse return .{};
        const pile = try carrier.behavior("CreateProjectilesAlongPathWhenCloseModel") orelse return .{};
        if (!travel.truth("reverse") or !(try pile.require("emission")).is("SingleEmissionModel")) return .{};
        return out.node(a, .{
            .kind = "spikeageddon",
            .speed = travel.value("speed"),
            .count = pile.value("amountOfProjectilesPerPath"),
            .reach = pile.value("range"),
            .launch = try frames(pile, "projectileCreationDelay"),
            .land = try frames(pile, "projectileLandingEffectDelay"),
            .shot = try shot(c, pile, "projectile"),
        });
    }
    if (b.is("ActivateSlowZoneOnAbilityModel") and b.value("mutationId").is("IceParagon:Eclipse")) {
        var traits = out.object();
        if (!try @import("zones.zig").zone(a, b, &traits)) return .{};
        var v = (try traits.items("zones"))[0];
        try out.extend(a, &v, .{ .kind = "eclipse", .duration = try frames(b, "lifetime") });
        return v;
    }
    if (b.is("CarpetBombAbilityModel") and (try b.require("singleEmissionModel")).is("SingleEmissionModel")) return out.node(a, .{
        .kind = "carpet",
        .count = out.integral(try b.number("numProjectiles")),
        .minimum = b.value("minPathDistance"),
        .delay = b.value("bomberDropDelay"),
        .offsets = try b.values("bomberEjectLocations"),
        .shot = try shot(c, b, "projectileModel"),
    });
    if (b.is("PrimordialWrathModel")) return out.node(a, .{
        .kind = "primordial",
        .minimum = b.value("cashPerSecondMin"),
        .maximum = b.value("cashPerSecondMax"),
        .fraction = b.value("depletionAsMultiplier"),
        .range = b.value("rangeMultiplier"),
        .spread = b.value("attackSpreadMultiplier"),
    });
    if (b.is("ActivateAttackCreateTowerPlacementModel")) return active.sequence(c, b);
    if (b.is("FinalStrikeModel") and (try b.require("emissionModel")).is("InstantDamageEmissionModel")) return out.node(a, .{
        .kind = "finalStrike",
        .delay = try frames(b, "countdown"),
        .interval = try frames(b, "launchRate"),
        .shot = try shot(c, b, "projectileModel"),
    });
    if (b.is("ArcaneMetamorphosisModel")) return out.node(a, .{ .kind = "metamorphosis", .cost = b.value("manaPerSecond") });
    if (b.is("PhoenixRebirthModel")) return out.node(a, .{
        .kind = "rebirth",
        .duration = try frames(b, "duration"),
        .cost = b.value("manaPerZombieZOMG"),
        .limit = b.value("maxZombieZOMGs"),
        .explosion = try shot(c, b, "projectileExplosionModel"),
        .zombie = try shot(c, b, "projectileZOMG"),
    });
    if (b.is("MorphTowerModel") and b.truth("mutateSelf") and b.truth("saveMutator") and
        try b.number("lifespan") == -1 and t.value("baseId").is("DanDMonke"))
    {
        return out.node(a, .{ .kind = "transform", .delay = try b.frames("morphDelay") });
    }
    if (b.is("FrozenCascadeModel")) return out.node(a, .{
        .kind = "cascade",
        .shot = try shot(c, b, "projectile"),
        .targets = try @import("scene.zig").csv(a, try b.text("towerId")),
        .limit = b.value("maxExplosions"),
        .speed = b.value("timeScale"),
    });
    if (b.is("FrozenBurialModel")) return out.node(a, .{
        .kind = "burial",
        .shot = try shot(c, b, "icewallProjectile"),
        .spacing = b.value("icewallSpacing"),
        .delay = b.value("icewallDelay"),
        .period = b.value("timePerIcewall"),
    });
    if (b.is("CreateProjectileOnAbilityActivateModel") and (t.value("baseId").is("Silas") or
        (t.value("baseId").is("IceMonkey") and (try b.require("emission")).is("SingleEmissionModel") and try b.number("chance") == 1) or
        (try b.require("emission")).is("SingleEmissionAtTowerModel"))) return out.node(a, .{
        .kind = "pulse",
        .shot = try shot(c, b, "projectile"),
    });
    if (b.is("FlightBoostAbilityModel")) return out.node(a, .{
        .kind = "flight",
        .duration = try frames(b, "lifespan"),
        .speed = b.value("moveSpeedMultiplier"),
    });
    if (b.is("DroneSwarmModel")) return @import("drones.zig").fleet(c, try b.require("droneSupportModel"), try frames(b, "duration"), try b.number("droneEndRadiusSquared"));
    if (b.is("UCAVModel")) {
        var unit = try @import("air.zig").deploy(c, try b.require("ucavTowerModel"));
        try out.extend(a, &unit, .{ .kind = "summon", .duration = try frames(b, "duration") });
        return unit;
    }
    if (t.value("baseId").is("AdmiralBrickell")) {
        if (b.is("BrickellFreezeMinesAbilityBuffModel")) return out.node(a, .{
            .kind = "blast",
            .duration = try frames(b, "lifespan"),
            .multiplier = b.value("multiplier"),
            .speed = b.value("projectileSpeedMultiplier"),
        });
        if (b.is("PlaceProjectileAtModel")) {
            const areas = try b.values("areaTypes");
            if (areas.len != 1 or try areas[0].integer() != 1 or !(try b.require("emissionModel")).is("SingleEmissionModel")) return .{};
            return out.node(a, .{
                .kind = "mine",
                .delay = try frames(b, "delay"),
                .radius = b.value("placementRadius"),
                .shot = try shot(c, b, "projectileModel"),
            });
        }
        if (b.any(&.{ "ActivateTowerDamageSupportZoneModel", "ActivateRateSupportZoneModel", "ActivatePierceSupportZoneModel", "ActivateVisibilitySupportZoneModel" })) return naval(a, b);
    }
    if (b.any(&.{ "ActivateTowerDamageSupportZoneModel", "ActivateRicochetSupportZoneModel", "ActivateDamageBypassSupportZoneModel", "ActivateProjectileSpeedSupportZoneModel" })) return localZone(a, b);
    if (b.any(&.{ "ActivateRateSupportZoneModel", "ActivateRangeSupportZoneModel", "ActivateDamageModifierSupportZoneModel" })) return supportZone(a, b);
    if (b.is("ActivateAttackModel") and t.value("baseId").is("Rosalia")) {
        const attack = try b.only("attacks") orelse return .{};
        const weapon = try attack.only("weapons") orelse return .{};
        const p = try weapon.require("projectile");
        const age = try p.behavior("AgeModel") orelse return .{};
        var result = try out.node(a, .{
            .kind = "missile",
            .reach = attack.value("range"),
            .radius = p.value("radius"),
            .persist = age.value("rounds"),
            .absolute = !age.truth("useRoundTime"),
            .lifetime = @as(u32, @intFromFloat(@import("../catalog/model.zig").roundEven(try age.number("lifespan") * 60))),
        });
        if (try p.behavior("CreateProjectilesInAreaModel")) |area| {
            if (!(try area.require("emissionModel")).is("SingleEmissionModel")) return .{};
            try out.extend(a, &result, .{
                .delay = area.value("initialDelayFrames"),
                .spread = area.value("range"),
                .payload = try shot(c, area, "projectileModel"),
                .area = .{ .interval = area.value("intervalFrames"), .count = area.value("maxProjectileCount") },
            });
        } else if (try p.behavior("KineticChargeProjectileModel")) |k| {
            try out.extend(a, &result, .{
                .delay = try frames(k, "deployTime"),
                .spread = k.value("deployRadiusMax"),
                .payload = try shot(c, k, "projectileExplosionModel"),
                .charge = .{
                    .duration = try frames(k, "duration"),
                    .threshold = k.value("damageTakenMaxAmount"),
                    .cap = k.value("maxAdditionalDamageAmount"),
                    .speed = k.value("travelSpeed"),
                },
            });
        } else return .{};
        return result;
    }
    if (b.is("ActivateAttackModel") or b.is("MarkedToPopModel")) return active.attackEffect(c, t, b);
    if (b.is("PauseAllOtherAttacksModel") or b.is("MutateRemoveAllAttacksOnAbilityActivateModel")) return out.node(a, .{
        .kind = "pause",
        .duration = try frames(b, "lifespan"),
        .excludeAbilities = b.is("PauseAllOtherAttacksModel") or b.truth("excludeAbilityAttacks"),
    });
    if (b.is("BiohackModel")) {
        const delay = try b.behavior("DelayedShutoffModel");
        return out.node(a, .{
            .kind = "biohack",
            .duration = try frames(b, "lifespan"),
            .count = b.value("affectedCount"),
            .damage = b.value("damageIncrease"),
            .shutoff = if (delay) |v| try frames(v, "shutoffTime") else 0,
            .towers = try b.values("filterTowers"),
        });
    }
    if (b.is("SyphonManaFromGraveyardsModel")) return out.node(a, .{ .kind = "syphonMana", .percent = b.value("percent") });
    if (b.is("SyphonFundingModel")) {
        const rule = try t.behavior("SyphonModel") orelse return .{};
        return out.node(a, .{ .kind = "syphon", .duration = try frames(b, "lifespan"), .multiplier = rule.value("multiplier"), .ignore = try rule.values("ignoreTags") });
    }
    if (b.is("LongArmOfLightModel")) return out.node(a, .{
        .kind = "light",
        .duration = try frames(b, "lifespan"),
        .scale = b.value("multiplier"),
        .radius = b.value("projectileRadiusMultiplier"),
        .immune = b.value("immuneBloonProperties"),
        .damage = b.value("damageIncrease"),
    });
    if (b.is("BloodSacrificeModel")) return out.node(a, .{
        .kind = "sacrifice",
        .duration = b.value("buffDurationFrames"),
        .xp = b.value("xpMultiplier"),
        .rate = b.value("rateBonusMultiplier"),
        .reach = b.value("rangeBonusMultiplier"),
        .bonus = b.value("bonusMultiplierPerSacrifice"),
        .step = b.value("bonusSacrificeAmount"),
        .cap = b.value("maxBonusCount"),
    });
    if (b.is("MoabBarrageModel")) {
        const dot = try b.require("damageOverTimeModel");
        return out.node(a, .{
            .kind = "barrage",
            .duration = b.value("durationFrames"),
            .targets = b.value("targets"),
            .amount = dot.value("damage"),
            .immune = dot.value("immuneBloonProperties"),
            .missiles = dot.value("numOfMissiles"),
            .initial = try frames(dot, "initialDelay"),
            .interval = try frames(dot, "interval"),
            .jitter = try frames(dot, "randomDelayMax"),
        });
    }
    if (b.is("MutateDamageOnAbilityModel") and src.ends(try b.text("targetDamageId"), "MainExplosionDamage")) return out.node(a, .{ .kind = "explosion", .duration = b.value("lifespanFrames"), .damage = b.value("damageIncrease") });
    if (b.is("ArtilleryCommandModel")) return out.node(a, .{ .kind = "artillery", .towers = [_]Text{ "BombShooter", "MortarMonkey" }, .duration = if (b.truth("givesBuff")) try b.int("buffFrames") else 0 });
    if (b.is("ActivateTempTargetPrioSupportZoneModel")) {
        const supplier = try b.require("targetSupplierModel");
        const bases = try b.find("filters", "FilterInBaseTowerIdModel") orelse return .{};
        if (supplier.is("TargetPointerModel") and try b.number("range") > 400) return out.node(a, .{
            .kind = "pointer",
            .duration = try frames(b, "lifespan"),
            .towers = try bases.values("baseIds"),
            .accuracy = b.value("accuracyImprovementPercent"),
        });
    }
    if (b.is("AbilityCreateTowerModel") and b.truth("isAirBasedTower")) return active.summon(c, try b.require("towerModel"));
    if (b.is("LeapingSwordModel")) return out.node(a, .{
        .kind = "blade",
        .delay = try frames(b, "landDelay"),
        .finish = try frames(b, "timeUntilFinish"),
        .weapon = try shot(c, b, "impactProjectileModel"),
        .area = try shot(c, b, "dotProjectileModel"),
    });
    if (b.is("SwordChargeModel")) return out.node(a, .{
        .kind = "blade",
        .delay = try frames(b, "initialDelay"),
        .finish = try frames(b, "endDelay"),
        .passes = b.value("iterations"),
        .weapon = try shot(c, b, "projectileModel"),
    });
    if (b.is("ActivateLightningRodZapModel")) return out.node(a, .{
        .kind = "zap",
        .duration = try frames(b, "duration"),
        .interval = try frames(b, "rate"),
        .delay = try frames(b, "delayPerJump"),
        .shot = try shot(c, b, "lightningRod"),
    });
    if (b.is("BonusLivesOnAbilityModel")) return out.node(a, .{ .kind = "lives", .amount = b.value("amount") });
    if (b.is("CashPerTowerInRangeModel")) return out.node(a, .{
        .kind = "bounty",
        .bad = b.fallback("badPopMultiplier", .{ .int = 0 }),
        .boss = b.fallback("bossSkullMultiplier", .{ .int = 0 }),
        .trees = try b.contains("towerIds", "DruidParagonTree"),
        .towers = try b.values("towerIds"),
        .tiers = try b.values("extraCashPerTier"),
        .base = b.value("baseCash"),
        .range = b.value("rangeIncrease"),
        .cap = b.value("maxCashGeneration"),
    });
    if (b.is("ActivateAttackUntillXAttacksModel") and try b.int("amtOfAttacks") == 1) {
        const attack = try b.only("attacks") orelse return .{};
        const weapon = try attack.only("weapons") orelse return .{};
        const q = try weapon.behavior("SniperParagonAbilityWeaponBehaviorModel") orelse return .{};
        const projectile = try weapon.require("projectile");
        if (try projectile.behavior("SniperParagonAbilityProjectileBehaviorModel") == null) return .{};
        const base = try q.int("baseShootingDamage");
        const step = @as(f32, @floatFromInt(base)) * try q.number("damageIncreasePerSecondPercentage") * (1.0 / 60.0);
        return out.node(a, .{
            .kind = "singleOut",
            .minimum = try q.frames("minimumShootingDelay"),
            .maximum = try q.frames("maximumShotingDelay"),
            .damage = base,
            .step = @as(i32, @intFromFloat(step)),
            .progress = q.value("maximumPercentageThroughMapBeforeFiring"),
        });
    }
    if (b.is("SniperAmmoSwapBehaviorModel") and b.truth("appliesToSelf")) {
        var maim: Node = .{};
        if (b.truth("isParagon")) {
            const stun = try b.only("paragonProjectileBehaviorsToAdd") orelse return .{};
            if (!stun.is("SlowMaimMoabModel")) return .{};
            maim = try @import("mutations.zig").describe(c, t, stun, 0);
        }
        return out.node(a, .{
            .duration = try frames(b, "abilityDuration"),
            .maim = maim,
            .kind = "ammo",
            .delay = try frames(b, "initialDelay"),
            .shots = b.value("amtOfAttacksBeforeExpire"),
            .limit = b.value("maxAmountOfTowersEffected"),
            .tiers = try b.values("towerTiers"),
            .radius = b.value("effectRange"),
            .damage = b.value("damageMultiplier"),
            .pierce = b.value("pierceIncrease"),
            .life = b.value("lifeSpanMultiplier"),
            .immune = b.value("newImmuneBloonProperties"),
        });
    }
    if (b.is("AbilityDamageAllModel")) return out.node(a, .{ .kind = "damageAll", .amount = b.value("damage"), .tags = try b.values("tags"), .include = b.value("inclusive") });
    if (b.is("GroundZeroBombBuffModel")) return out.node(a, .{ .kind = "bombBuff", .duration = try frames(b, "lifespan"), .damage = b.value("damageIncrease") });
    if (b.is("ImmunityModel")) return out.node(a, .{ .kind = "immunity", .duration = try frames(b, "lifespan"), .exclude = try b.values("excludeTags") });
    if (b.is("IncreaseRangeModel")) return out.node(a, .{ .kind = "increaseRange", .duration = b.value("lifespanFrames"), .factor = b.value("multiplier"), .add = b.value("addative") });
    if (b.is("TakeAimModel")) return out.node(a, .{
        .kind = "takeAim",
        .duration = b.value("lifespanFrames"),
        .factor = b.value("rangeModifier"),
        .spread = b.value("spreadModifier"),
        .remove = try immunity(b.text("immunitiesGranted") catch ""),
    });
    if (b.is("MorphTowerModel") and b.truth("mutateAll") and !b.truth("mutateSelf") and !b.truth("morphDelay")) {
        const model = try b.child("secondaryTowerModel") orelse return .{};
        if (model.id == t.id) return .{};
        const attack = try @import("resolve.zig").profile(a, try c.tower(model));
        return out.node(a, .{
            .kind = "morph",
            .duration = try frames(b, "lifespan"),
            .weapon = attack,
            .limit = b.value("maxTowers"),
            .maxCost = b.value("maxCost"),
            .maxTier = b.value("maxTier"),
            .towers = try b.values("affectListArray"),
            .allowUpgrade = b.value("canTowerStillUpgrade"),
            .excluded = try b.values("ignoreWithMutatorsList"),
        });
    }
    if (b.is("TurboModel")) return out.node(a, .{
        .kind = "turbo",
        .duration = try frames(b, "lifespan"),
        .rate = b.value("multiplier"),
        .damage = b.value("extraDamage"),
        .radius = b.value("projectileRadiusScaleBonus"),
        .block = !b.truth("dontBlockActivation"),
        .camo = try @import("knowledge.zig").Selection.targets(t, c.selection.camo),
    });
    if (b.is("DamageUpModel")) return out.node(a, .{ .kind = "turbo", .duration = b.value("lifespanFrames"), .rate = 1, .damage = b.value("additionalDamage"), .radius = 0, .block = true, .camo = try @import("knowledge.zig").Selection.targets(t, c.selection.camo) });
    if (b.is("CallToArmsModel")) return out.node(a, .{ .kind = "arms", .duration = try frames(b, "lifespan"), .factor = b.value("multiplier"), .local = b.value("useRadius"), .name = b.value("mutatorId") });
    // DoorGunnerModModel.Mutate (15f42b0) links the existing Redeploy
    // behavior with the two independently added abilities on this tower.
    if (b.is("RedeployModel") and (!b.truth("isDoorGunnerActive") or try c.selection.air.gunner(t))) return out.node(a, .{ .kind = "redeploy", .duration = b.value("towerSuspendFrames") });
    if (b.is("DoorGunnerModel") and (t.value("baseId").is("PortableLakePro") or try c.selection.air.gunner(t))) return out.node(a, .{ .kind = "doorGunner" });
    if (b.is("DeployModel") and (t.value("baseId").is("PortableLakePro") or try c.selection.air.gunner(t))) return out.node(a, .{ .kind = "deployCargo" });
    if (b.is("DarkshiftModel")) {
        var result = try out.node(a, .{ .kind = "shift", .duration = try frames(b, "towerSpawnDelay"), .local = b.value("restrictToTowerRadius") });
        if (b.truth("createProjectileOnFinish")) {
            if (!(try b.require("projectileEmission")).is("SingleEmissionAtTowerModel")) return .{};
            try out.put(a, &result, "shot", try shot(c, b, "createProjectileOnFinish"));
        }
        return result;
    }
    if (b.is("AbilityReduceCooldownOnLivesLostModel")) return out.node(a, .{
        .kind = "relief",
        .delay = try b.number("delaySeconds") * 60,
        .amount = try b.number("reductionSeconds") * 60,
        .startDelayed = b.value("startDelayed"),
    });
    if (b.is("WarcryModel")) return out.node(a, .{
        .kind = "warcry",
        .interval = b.value("attackIntervalFrames"),
        .duration = b.value("maxDurationFrames"),
        .distance = b.value("projectileTravelDistance"),
        .range = b.value("targetRange"),
        .shot = try shot(c, b, "projectileModel"),
    });
    if (b.is("ActivateNearbyOnLeakAbilitiesOnAbilityModel") and b.truth("useTowerRange")) return out.node(a, .{ .kind = "battlecry" });
    if (b.is("ActivateIgnoreStunSupportZoneModel") and b.truth("oneShotInRange") and b.truth("useTowerRange") and b.truth("canEffectThisTower")) return out.node(a, .{
        .kind = "resist",
        .duration = try frames(b, "lifespan"),
        .names = try b.values("stunMutators"),
    });
    if (b.is("ImfLoanModel")) return out.node(a, .{ .kind = "loan", .amount = b.value("amount"), .rate = b.value("incomeRecoveryRate") });
    if (b.is("OverclockModel")) return out.node(a, .{
        .kind = "overclock",
        .paragon = if (b.truth("isParagonMode")) b.value("paragonDurationMultiplier") else graph.Value{ .int = 0 },
        .radius = b.fallback("paragonZoneRange", .{ .int = 0 }),
        .zone = b.fallback("paragonZoneLifespanFrames", .{ .int = 0 }),
        .rate = b.value("rateModifier"),
        .village = b.value("villageRangeModifier"),
        .duration = b.value("lifespanFrames"),
        .tiers = try b.values("tierBasedDurationMultiplier"),
    });
    if (b.is("OverclockPermanentModel")) return out.node(a, .{ .kind = "ultra", .village = b.value("villageRangeModifier"), .rate = b.value("rateModifier"), .limit = b.value("maxStacks") });
    if (b.is("MonkeyFanClubModel")) return out.node(a, .{
        .kind = "club",
        .duration = try frames(b, "lifespan"),
        .maxTier = b.value("maxTier"),
        .count = b.value("towerCount"),
        .reach = b.value("range"),
        .rate = b.value("reloadModifier"),
        .radius = b.value("projectileRadius"),
        .immune = b.value("immuneBloonProperties"),
        .damage = b.value("bonusDamage"),
        .pierce = b.value("bonusPierce"),
        .eject = .{ b.value("ejectX"), b.value("ejectY"), b.value("ejectZ") },
    });
    return .{};
}
