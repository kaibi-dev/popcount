//! AttackModel and WeaponModel projections. Keep per-weapon counters, paired
//! emitters and secondary projectiles distinct from targeting state.
const std = @import("std");
const graph = @import("graph.zig");
const out = @import("output.zig");
const emit = @import("emission.zig");
const filter = @import("filters.zig");
const special = @import("spawners.zig");
const Compiler = @import("compiler.zig").Compiler;
const Record = graph.Record;
const Value = graph.Value;
const Text = out.Text;
const Node = out.Node;
const zero = Value{ .int = 0 };

fn rules(c: *const Compiler, w: Record) !Node {
    const a = c.a;
    var row = out.object();
    var it = try w.list();
    while (try it.next()) |q| {
        if (q.is("CritMultiplierModel")) {
            try out.put(a, &row, "critical", .{ q.value("lower"), q.value("upper"), @as(i32, @intFromFloat(try q.number("damage"))), q.value("distributeToChildren") });
        } else if (q.is("LifeBasedAttackSpeedModel")) {
            try out.put(a, &row, "lifeRate", .{ q.value("ratePerLife"), q.value("lifeCap"), q.value("baseRateIncrease") });
        } else if (q.is("PierceFromLivesGainedModel")) {
            try out.put(a, &row, "lifePierce", .{ q.value("piercePercentPerLife"), q.value("lifeCap") });
        } else if (q.is("RandomAngleOffsetModel")) {
            try out.put(a, &row, "randomAngle", @as(f64, try q.number("maxOffset")) - try q.number("minOffset"));
        } else if (q.is("WeaponRateMinModel")) {
            try out.put(a, &row, "minRate", q.value("min"));
        } else if (q.is("BloonDistanceRateBonusModel")) {
            try out.append(a, &row, "rateFactors", .{ "distance", q.value("rateBonusPerRange"), q.value("rangeMax") });
        } else if (q.is("LeakDangerAttackSpeedModel")) {
            try out.append(a, &row, "rateFactors", .{ "leak", q.value("maxRateIncreasePercent") });
        } else if (q.is("StandoffModel")) {
            try out.append(a, &row, "rateFactors", .{ "standoff", q.value("maxRateIncrease"), q.value("rateDecreasePerBloon") });
        } else if (q.is("VagrantWeaponBehaviorModel")) {
            try out.append(a, &row, "rateFactors", .{ "zone", q.value("noTowersRateBonus"), q.value("towerRangeBonusReduction"), q.value("bloonInRangeAttackSpeedBuff"), q.value("maxBloonAttackSpeedBuff") });
        } else if (q.is("CritRollWithDistanceModel") or q.is("CritRollModel")) {
            try out.put(a, &row, "critRoll", .{ q.value("chance"), q.fallback("bonusPerDistance", zero), q.value("damageMultiplier"), q.value("damageAdditive") });
        } else if ((q.is("BurstWeaponBehaviorModel") or q.is("BurstWeaponIncreasingArcBehaviorModel")) and q.truth("alwaysEmptyClip")) {
            try out.put(a, &row, "emptyClip", true);
        } else if (q.is("TheBlazingSunModel")) {
            const burn = try q.child("burnBehaviorModel") orelse continue;
            const area = try q.child("burnBehaviorArea") orelse continue;
            const emission = try q.child("emission") orelse continue;
            const direct = try @import("mutations.zig").describe(c, w, burn, 0);
            if (!direct.exists()) continue;
            const splash = try @import("projectile.zig").resolve(a, try c.shot(area, emission, 0), 0);
            try out.put(a, &row, "heat", .{ .limit = q.value("maxStacks"), .threshold = q.value("stacksToBurn"), .bonus = q.value("attackSpeedPerStack"), .reset = q.value("debuffExpiresAfterFrames"), .burn = direct, .area = splash });
        }
    }
    return row;
}

pub fn loadout(c: *const Compiler, w: Record, p: ?Record, e: ?Record) !Node {
    const a = c.a;
    const extra = if (e != null and e.?.is("MultiEmissionModel")) try e.?.child("secondaryProjectileModel") else null;
    const limit = try w.behavior("JungleVineLimitProjectileModel");
    const pause = try w.behavior("PauseOtherAttacksModel");
    // RateBasedAnimationOffset.Initialise / UpdatedModel (fb5dc0, fb5ea0)
    // truncate after scaling the offset in seconds by the model rate.
    const animation = if (try w.behavior("RateBasedAnimationOffsetModel")) |timing| blk: {
        const base = try timing.number("baseRate");
        if (base <= 0) return error.InvalidAnimationRate;
        break :blk out.ticks((try w.number("rate") / base) * try timing.number("offset"), 0);
    } else try w.frames("animationOffset");
    var row = if (p) |shot| try c.projectile(shot, 0) else try out.node(a, .{ .projectile = null });
    try out.extend(a, &row, .{
        .name = w.name(),
        .weaponId = w.value("modelName"),
        .rate = w.value("rate"),
        .rateFrames = try w.frames("rate"),
        .pauseOthers = if (pause) |v| v.value("durationFrames") else zero,
        .vineLimit = if (limit) |v| .{ v.value("limit"), v.value("delayInFrames") } else null,
        .multiInstant = if (e != null and e.?.is("MultiInstantEmissionModel")) e.?.value("amount") else zero,
        .weaponRules = try rules(c, w),
        .paired = if (extra) |v| try c.projectile(v, 0) else null,
        .animationOffsetFrames = animation,
        .startInCooldown = w.value("startInCooldown"),
        .customStartCooldownFrames = @max(0, try w.frames("customStartCooldown")),
        .ejectX = w.value("ejectX"),
        .ejectY = w.value("ejectY"),
        .ejectZ = w.value("ejectZ"),
        .useAttackPosition = w.truth("useAttackPosition"),
        .fireWithoutTarget = w.value("fireWithoutTarget"),
        .salvo = try emit.sequence(c, w, e),
        .emission = if (e) |v| v.kind() else null,
        .weaponBehaviors = try out.kinds(a, w, "behaviors"),
    });
    if (e) |v| if (v.is("EmitFromSharedTowersModel")) {
        try out.put(a, &row, "emitters", if (v.truth("isUsingSharedRange")) try v.values("sharedTowerTypes") else &.{});
        try out.put(a, &row, "emission", "SingleEmissionModel");
    };
    if (try w.behavior("MagusPerfectusGraveyardModel")) |q| try out.put(a, &row, "manaChange", q.value("graveyardManaChange"));
    if (try w.behavior("SpinModel")) |spin| try out.put(a, &row, "spin", try spin.number("rotationPerSecond") * @as(f32, 1.0 / 60.0));
    try emit.arc(a, &row, e);
    return row;
}

pub fn weapon(c: *const Compiler, w: Record, parent: ?Record) !Node {
    const a = c.a;
    const p = try w.child("projectile");
    const e = try w.child("emission");
    if (try w.behavior("SwapProjectileModel")) |swap| return jetpack(c, w, swap, e);
    var row = try loadout(c, w, p, e);
    if (e) |v| if (v.is("NecromancerEmissionModel") or v.is("PrinceOfDarknessEmissionModel")) {
        try special.necro(c, w, v, &row);
    };
    if (parent) |owner| if (p) |v| {
        try special.mixture(c, owner, v, &row);
        try special.sentry(c, owner, v, &row);
        if (try owner.behavior("RandomPositionModel")) |points| {
            if (points.value("areaType").is("water") and v.value("id").is("SeaMineThrowing")) {
                try out.put(a, &row, "deployment", .{
                    .start = points.value("minDistance"),
                    .end = points.value("maxDistance"),
                    .spacing = points.value("pointDistance"),
                    .radius = points.value("targetRadius"),
                    .ideal = points.value("idealDistanceWithinTrack"),
                    .category = 0,
                    .area = "water",
                });
            }
        }
        try special.trap(c, w, v, &row);
        if (try w.behavior("SubTowerFilterModel")) |limit| {
            try special.ward(c, owner, v, limit, &row);
            try special.carrier(c, w, v, limit, &row);
        }
    };
    if (try w.behavior("RandomRateModel")) |q| try out.put(a, &row, "randomRate", try q.frames("offsetRate"));
    if (try w.behavior("BonusProjectileAfterIntervalModel")) |q| {
        if (q.truth("useTowerPosition")) try out.put(a, &row, "bonusProjectile", .{
            .interval = q.value("interval"),
            .cooldown = try q.frames("cooldown"),
            .shot = try loadout(c, w, try q.child("projectileModel"), try q.child("emissionModel")),
        });
    }
    var it = try w.list();
    var alt = out.array(a);
    while (try it.next()) |q| if (q.is("AlternateProjectileModel")) {
        const other = try q.child("projectile") orelse return row;
        const emission = try q.child("emissionModel") orelse e;
        if (try q.number("interval") <= 0) return row;
        try out.add(a, &alt, .{
            .shot = try loadout(c, w, other, emission),
            .interval = q.value("interval"),
            .priority = q.value("priority"),
        });
    };
    const options = try alt.list();
    if (options.len == 1) {
        try out.extend(a, &row, .{ .alternate = options[0].get("shot"), .swapEvery = options[0].get("interval") });
    } else if (options.len > 1) try out.put(a, &row, "alternates", alt);
    return row;
}

// SwapProjectile.GetProjectile (fb9610) is followed by a separate
// counter for each projectile. Ejection offsets belong to the swap model.
fn jetpack(c: *const Compiler, w: Record, swap: Record, e: ?Record) !Node {
    const a = c.a;
    const laser = try swap.require("projectileModelA");
    const bomb = try swap.require("projectileModelB");
    var first = try loadout(c, w, laser, e);
    var other = try loadout(c, w, bomb, e);
    var actions = first.get("weaponBehaviors");
    for ([_]Text{ "SwapProjectileModel", "ChangeProjectilePerEmitModel", "DuplicateProjectilePerEmitModel" }) |key|
        actions = try out.without(a, actions, key);
    const left = .{
        .ejectX = swap.value("ejectXForA"),
        .ejectY = swap.value("ejectYForA"),
        .ejectZ = swap.value("ejectZForA"),
        .weaponBehaviors = actions,
    };
    try out.extend(a, &first, left);
    try out.extend(a, &other, .{
        .ejectX = swap.value("ejectXForB"),
        .ejectY = swap.value("ejectYForB"),
        .ejectZ = swap.value("ejectZForB"),
        .weaponBehaviors = actions,
    });
    if (try w.behavior("ChangeProjectilePerEmitModel")) |q| {
        if (!@import("source.zig").eq((try q.require("originalProjectileModel")).name(), laser.name())) return error.UnknownWeaponBehavior;
        var extra = try loadout(c, w, try q.require("changedProjectileModel"), e);
        try out.extend(a, &extra, left);
        try out.extend(a, &first, .{ .alternate = extra, .swapEvery = q.value("forProjectileCount") });
    }
    if (try w.behavior("DuplicateProjectilePerEmitModel")) |q| {
        if (!@import("source.zig").eq((try q.require("originalProjectileModel")).name(), bomb.name())) return error.UnknownWeaponBehavior;
        try out.put(a, &other, "duplicates", .{
            .interval = q.value("forProjectileCount"),
            .count = q.value("additionalProjectiles"),
            .angle = q.value("angleOffset"),
        });
    }
    try out.put(a, &first, "other", other);
    return first;
}

fn value(r: ?Record, key: Text, fallback: Value) Value {
    return if (r) |v| v.value(key) else fallback;
}

pub fn attack(c: *const Compiler, model: Record, marking: bool) !Node {
    const a = c.a;
    const gate = try model.behavior("AttackFilterModel");
    const required = if (gate) |q| try q.find("filters", "FilterIfAttackHasTargetModel") else null;
    const minimum = try model.behavior("AttackMinimumRangeModel");
    const invisible = if (gate) |q| try q.find("filters", "FilterInvisibleModel") orelse try q.find("filters", "FilterInvisibleSubIntelModel") else null;
    const local = try model.behavior("RotateToTargetAttackOffsetModel");
    const rotation = local orelse try model.behavior("RotateToTargetModel");
    const elite = try model.behavior("TargetEliteTargettingModel");
    const pointer = try model.behavior("RotateToPointerModel");
    const track = try model.behavior("TargetTrackModel");
    const fallback = try model.behavior("TargetTrackOrDefaultModel");
    const acid = try model.behavior("TargetTrackOrDefaultAcidPoolModel");
    const pool = value(acid, "isActive", .none).truth();
    const point = try model.behavior("TargetSelectedPointModel");
    const select = pointer == null and value(point, "startWithClosestTrackPoint", .none).truth();
    var closest = select or value(fallback, "useClosestTrack", .none).truth();
    var offset = value(track, "maxOffset", value(fallback, "maxTrackOffset", if (select or pool) zero else .none));
    if (try model.behavior("CloseTargetTrackModel")) |q| {
        closest = true;
        offset = q.value("maxOffset");
    }
    var shared = false;
    var sight = false;
    var specific = false;
    var list = try model.list();
    while (try list.next()) |q| {
        if (!q.truth("isSharedRangeEnabled")) continue;
        shared = true;
        sight = sight or q.truth("shareLineOfSight");
        specific = specific or q.truth("isGettingRangeFromSpecificTower");
    }
    var priority: ?Text = null;
    for ([_]Text{ "First", "Close", "Last", "Strong" }, [_]Text{ "TargetFirstAirUnitModel", "TargetCloseAirUnitModel", "TargetLastAirUnitModel", "TargetStrongAirUnitModel" }) |name, key| {
        if (try model.behavior(key) != null) {
            priority = name;
            break;
        }
    }
    var weapons = out.array(a);
    var it = try model.children("weapons");
    while (try it.next()) |w| try out.add(a, &weapons, try weapon(c, w, model));
    var result = try out.fields(a, model, &.{ "range", "offsetX", "offsetY", "attackThroughWalls", "fixedRange", "framesBeforeRetarget" });
    if (local) |q| try out.put(a, &result, "independentRotation", q.truth("alwaysIgnoreParentRotation"));
    if (try model.behavior("RotateToTargetAirUnitModel") != null) try out.put(a, &result, "rotateAirUnit", true);
    var aim_height: f32 = 0;
    if (rotation) |q| {
        if (q.truth("useThrowMarkerHeight")) {
            var markers = try model.children("weapons");
            while (try markers.next()) |w| aim_height = @max(aim_height, try w.number("ejectZ"));
        }
        if (q.truth("useMainAttackRotation")) try out.put(a, &result, "useMainRotation", true);
        if (q.truth("onlyRotateDuringThrow")) try out.put(a, &result, "rotateDuringThrow", true);
    }
    if (try model.behavior("TargetFirstWithPreferenceModel")) |v| try out.put(a, &result, "preference", try v.values("priorityBloonTagsList"));
    try out.extend(a, &result, .{
        .name = model.name(),
        .priority = priority,
        .elite = value(elite, "percentageThroughMap", .none),
        .gatedBy = value(required, "attackName", .none),
        .minimum = value(minimum, "minimumRange", zero),
        .targetFilter = try filter.describe(a, gate, .{ .marking = marking, .fighter = try model.behavior("FighterPilotPatternFirstModel") != null, .parent_range = try model.behavior("PursuitSettingCustomModel") != null }),
        .targetInvisible = value(invisible, "isActive", .none).truth(),
        .inactiveCamoFilter = if (invisible) |q| q.is("FilterInvisibleModel") and !q.truth("isActive") else false,
        .disabled = model.value("disableOnCreate"),
        .mount = value(rotation, "additionalRotation", zero),
        .turnRate = value(pointer, "rate", zero),
        .aimHeight = if (pointer) |q| try q.number("weaponEjectZ") else aim_height,
        .trackOffset = offset,
        .closest = closest,
        .selectPoint = select,
        .trackFallback = pool,
        .pointOnly = select and try model.behavior("TargetFirstPrioCamoModel") == null and try model.behavior("TargetFirstModel") == null,
        .onlyActivePaths = value(track, "onlyTargetPathsWithBloons", .none).truth(),
        .shared = shared,
        .shareSight = sight,
        .specificSource = specific,
        .suppliesRange = model.value("addsToSharedGrid"),
        .gridRange = model.value("sharedGridRange"),
        .behaviors = try out.kinds(a, model, "behaviors"),
        .weapons = weapons,
    });
    return result;
}
