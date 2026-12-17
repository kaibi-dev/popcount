//! Travel, collision and secondary effects that add fields to a projectile.
const std = @import("std");
const graph = @import("graph.zig");
const out = @import("output.zig");
const filter = @import("filters.zig");
const stages = @import("stages.zig");
const csv = @import("scene.zig").csv;
const Compiler = @import("compiler.zig").Compiler;
const Record = graph.Record;
const Text = out.Text;
const Node = out.Node;
const Allocator = std.mem.Allocator;
const per_frame: f32 = 1.0 / 60.0;

pub fn seek(a: Allocator, p: Record) !Node {
    if (try p.behavior("AdoraTrackTargetModel") orelse try p.behavior("TrackTargetAfterDelayModel")) |q| {
        const delayed = q.is("TrackTargetAfterDelayModel");
        if (delayed and !(try q.value("targetType").pair())[0].is("Random")) return error.UnsupportedPursuit;
        return out.node(a, .{ .distance = 99999, .lifetimeRange = false, .retarget = delayed or !try q.flag("hasSingleTarget"), .delay = if (delayed) try q.frames("delay") else 0, .angle = 360, .turnRate = q.value("rotation"), .pursuit = .{ .minimum = q.value("minimumSpeed"), .maximum = q.value("maximumSpeed"), .acceleration = q.value("acceleration"), .@"align" = q.value("accelerateInAngle"), .brake = q.value("startDeceleratingIfAngleGreaterThan"), .frames = try q.frames("lifespan") } });
    }
    const q = try p.behavior("TrackTargetModel") orelse try p.behavior("TrackTargetWithinTimeModel") orelse return .{};
    return out.node(a, .{ .distance = q.value("distance"), .lifetimeRange = q.value("useLifetimeAsDistance"), .retarget = q.value("trackNewTargets"), .always = q.value("constantlyAquireNewTarget"), .angle = if (q.truth("ignoreSeekAngle")) graph.Value{ .int = 360 } else q.value("maxSeekAngle"), .turnRate = q.value("turnRate"), .time = q.fallback("timeInFrames", .{ .int = 0 }), .expire = q.value("expireOnContactTarget") });
}

pub fn curve(a: Allocator, model: ?Record) !Node {
    const q = model orelse return .{};
    if (!try q.flag("destroyAtEndOfPath")) return .{};
    var path = out.array(a);
    for (try q.values("path")) |v| {
        if (v != .tuple or v.tuple.len != 3 or v.tuple[2].truth()) return .{};
        try out.add(a, &path, .{ -(try v.tuple[0].number()), v.tuple[1] });
    }
    if (!path.nonempty()) return .{};
    if ((try q.values("easePath")).len == 0) return path;
    var ease = out.array(a);
    for (try q.values("easePath")) |v| {
        if (v != .tuple or v.tuple.len != 3) return error.InvalidEase;
        try out.add(a, &ease, v.tuple[0..2]);
    }
    return out.node(a, .{ .path = path, .ease = ease });
}

pub fn cleanse(a: Allocator, p: Record) !Node {
    var it = try p.list();
    var rows = out.array(a);
    var found = false;
    while (try it.next()) |q| {
        if (!q.is("RemoveBloonModifiersModel")) continue;
        found = true;
        const effect = try cleanseRule(a, q);
        if (effect.nonempty()) try out.add(a, &rows, effect);
    }
    if (!found) return .{};
    return if ((try rows.list()).len == 1) try rows.at(0) else rows;
}

fn cleanseRule(a: Allocator, q: Record) !Node {
    var clear = out.array(a);
    for ([_]Text{ "cleanseRegen", "cleanseCamo", "cleanseLead", "cleanseFortified" }) |k| if (try q.flag(k)) try out.add(a, &clear, k);
    if (!clear.nonempty()) return clear;
    return out.node(a, .{ .clear = clear, .onDamage = q.value("cleanseOnlyIfDamaged"), .exclude = try q.values("bloonTagExcludeList"), .explicit = try q.values("bloonTagExplicitList") });
}

fn heat(a: Allocator, p: Record, q: Record) !Node {
    const pierce = try p.behavior("PierceUpTowersModel");
    const value = try p.behavior("DamageUpTowersModel");
    const tag = try p.behavior("DamageUpTagTowersModel");
    return out.node(a, .{ .duration = try q.frames("lifespan"), .pierce = if (pierce) |v| v.value("increase") else graph.Value{ .int = 0 }, .damage = if (value) |v| v.value("increase") else graph.Value{ .int = 0 }, .tag = if (tag) |v| try filter.modifier(a, try v.require("damageModifierForTagModel")) else null });
}

pub fn apply(c: *const Compiler, row: *Node, p: Record, q: Record, depth: u8) !void {
    if (q.is("SilasApplyRimeModel")) return out.put(c.a, row, "rime", try @import("frost.zig").rime(c, q, depth));
    if (q.is("AddCorvusManaModel")) return out.put(c.a, row, "manaOnEmit", q.value("amountOnEmit"));
    if (q.is("SilasTrackTargetModel")) return out.put(c.a, row, "frostTracking", .{
        .minimum = (try q.number("minimumSpeed")) * (@as(f32, 1) / 60),
        .acceleration = (try q.number("acceleration")) * (@as(f32, 1) / 60),
        .delay = try q.frames("projectileWaitTime"),
    });
    if (q.is("PsiEffectModel") or q.is("PsiPsionicScreamModel")) {
        const scream = q.is("PsiPsionicScreamModel");
        const spec = if (scream) try q.require("psiEffectModel") else q;
        const resonance = try spec.child("projectileOnBloonDestroyModel");
        const emission = try spec.child("emissionOnBloonDestroy");
        if (resonance != null and (emission == null or !emission.?.is("SingleEmissionModel"))) return;
        try out.put(c.a, row, "psi", .{
            .damage = spec.value("damagePerTick"),
            .tick = spec.value("tickRate"),
            .maximum = try spec.frames("maxDuration"),
            .penalty = spec.value("superCeramicPenalty"),
            .resonance = if (resonance) |v| try c.shot(v, emission, depth + 1) else Node{},
            .scream = if (scream) .{
                .chance = q.value("psiEffectChance"),
                .low = q.value("distractDistanceMin"),
                .high = q.value("distractDistanceMax"),
                .speed = q.value("speedMultiplier"),
            } else null,
        });
        return;
    }
    const a = c.a;
    const stage = try stages.sky(c, q, depth);
    if (stage.exists()) return out.append(a, row, "sky", stage);
    if (q.is("SaudaAfflictionDamageModifierModel")) {
        try out.put(a, row, "affliction", .{ .stun = .{ q.value("lv7NonMoabBonus"), q.value("lv7MoabBonus") }, .status = .{ q.value("lv11NonMoabBonus"), q.value("lv11MoabBonus") }, .layer = .{ q.value("lv19NonMoabBonus"), q.value("lv19MoabBonus") } });
    } else if (q.is("ClearHitBloonsWhenNoLongerCollidingModel")) {
        try out.put(a, row, "clearOnExit", true);
    } else if (q.is("TravelAlongPathModel")) {
        try out.put(a, row, "rail", .{ .reverse = q.value("reverse"), .rotate = !q.truth("disableRotateWithPathDirection"), .lerp = q.value("rotationLerp") });
    } else if (q.is("TranceBloonModel")) {
        const fake = try q.require("fakeDamage");
        try out.put(a, row, "trance", .{ .speed = q.value("speedMultiplier"), .moab = q.value("moabOrbitSpeed"), .duration = try q.frames("duration"), .cooldown = try q.frames("cooldown"), .radius = q.value("orbitRadius"), .cap = q.value("maxDotDamage"), .immune = fake.value("immuneBloonProperties") });
    } else if (q.is("CreateGreatWhiteEffectModel")) {
        try out.put(a, row, "shark", try stages.shark(c, q, depth));
    } else if (q.is("CollideOnlyWithTargetModel")) {
        try out.put(a, row, "bound", q.value("collideWithFirstIfInvalidTarget"));
    } else if (q.is("JungleVineEffectModel")) {
        try out.put(a, row, "vineAge", try (try q.require("ageingDestroyModel")).frames("time"));
    } else if (q.is("MorphBloonModel")) {
        if (q.value("bloonId").is("Red")) try out.put(a, row, "morph", "Red");
    } else if (q.is("LightningModel")) {
        const split = try q.child("emissionModel") orelse return;
        if (split.is("SingleEmissionModel")) try out.put(a, row, "lightning", .{ .splits = q.value("splits"), .reach = q.value("splitRange"), .delay = try q.frames("delay"), .last = q.value("targetLast") });
    } else if (q.is("CarryBloonModel")) {
        try out.put(a, row, "carry", .{
            .targets = try q.values("bloonTags"),
            .colliders = try q.values("bloonToDamageTags"),
            .damage = out.integral(try q.number("damageToBloonOnCollide")),
            .step = try q.number("carrySpeed") * per_frame,
        });
    } else if (q.is("DamageModifierForLifeBelowMaxModel")) {
        try out.put(a, row, "belowLife", .{ q.value("lifeThreshold"), q.value("multiplierPerLifeBelowThreshold") });
    } else if (q.is("DamageModifierForManaShieldModel")) {
        try out.put(a, row, "perShield", q.value("multiplierPerShield"));
    } else if (q.is("ProjectileCreateShieldOnPopModel")) {
        try out.put(a, row, "shieldOnPop", .{ q.value("shieldPerPop"), q.value("maxExtraShield") });
    } else if (q.is("DamageModifierPrimordialWrathModel")) {
        try out.put(a, row, "primordial", .{ q.value("rbeThreshold"), q.value("damageMultiplier"), q.value("maxDamageMultiplier"), q.value("extraRbePerBossSkull") });
    } else if (q.is("DamageModifierWrathModel")) {
        try out.put(a, row, "wrath", .{ q.value("rbeThreshold"), q.value("damage"), q.value("maxDamageBoost") });
    } else if (q.is("ProjectileZeroRotationModel")) {
        try out.put(a, row, "zeroRotation", true);
    } else if (q.is("FallToGroundModel")) {
        try out.put(a, row, "fall", .{ q.value("timeToTake"), q.value("groundOffset"), q.value("expireOnContact") });
    } else if (q.is("AccelerateModel")) {
        try out.put(a, row, "accelerate", .{ q.value("acceleration"), q.value("maxSpeed"), q.value("turnRateChange"), q.value("maxTurnRate"), q.value("decelerate") });
    } else if (q.is("TravelCurvyModel")) {
        try out.put(a, row, "curvy", .{ q.value("maxTurnAngle"), try q.number("turnRate") * per_frame });
    } else if (q.is("ScaleProjectileOverTimeModel")) {
        try out.extend(a, row, .{ .sizeGrowth = .{ q.value("baseScale"), q.value("maxScale"), q.value("scalePerSecond") }, .split = q.truth("bonusProjectileModel") });
    } else if (q.is("ScaleDamageWithTimeModel")) {
        try out.put(a, row, "damageGrowth", .{ q.value("baseDamage"), q.value("maxDamage"), q.value("scalePerSecond") });
    } else if (q.is("IgnoreCollisionAfterCollideModel")) {
        try out.put(a, row, "contactDelay", try q.frames("timeAfterCollide"));
    } else if (q.is("RetargetOnContactModel")) {
        const target = (try q.value("targetType").pair())[0];
        if (target.is("") or target.is("Close")) try out.put(a, row, "bounce", .{ .distance = q.value("distance"), .minimum = q.value("minDistance"), .limit = q.value("maxBounces"), .delay = try q.frames("delay"), .expire = q.value("expireIfNoTargetFound"), .nearest = target.truth() });
    } else if (q.is("ProjectileBlockerCollisionReboundModel")) {
        try out.put(a, row, "rebound", q.value("clearCollidedWith"));
    } else if (q.is("MapBorderReboundModel")) {
        try out.put(a, row, "borderRebound", q.value("clearCollidedWith"));
    } else if (q.is("ExpireProjectileAtScreenEdgeModel")) {
        try out.put(a, row, "screenEdge", true);
    } else if (q.is("InstantModel")) {
        try out.put(a, row, "instantPosition", .{
            .fixed = q.truth("dontFollowTarget"),
            .expire = q.truth("destroyIfInvalid"),
            .ignore_z = q.truth("ignoreTargetZ"),
        });
        if (p.truth("canCollideWithBloons") or q.truth("dontFollowTarget") and try p.behavior("CreateProjectileOnIntervalModel") != null) try out.put(a, row, "atTarget", true);
    } else if (q.is("RefreshPierceModel")) {
        try out.put(a, row, "refresh", @max(1, try q.frames("interval")));
    } else if (q.is("BrickellFreezeOtherMinesModel")) {
        try out.put(a, row, "mineDelay", try q.frames("freezeDuration"));
    } else if (q.is("DestroyProjectileIfTowerDestroyedModel") or q.is("ExpireProjectileOnParentDestroyedModel")) {
        try out.put(a, row, "ownerRequired", true);
    } else if (q.is("WindModel")) {
        const wind = .{ .low = q.value("distanceMin"), .high = q.value("distanceMax"), .chance = q.value("chance"), .constant = q.value("constantSpeed"), .speed = q.value("speedMultiplier"), .tags = try q.values("distanceScaleForTagsTagsList"), .scale = q.value("distanceScaleForTags"), .moabs = q.value("affectMoab"), .match = try q.values("tagFilter"), .inclusive = q.value("tagInclusive") };
        if (!row.has("wind")) try out.put(a, row, "wind", wind) else try out.append(a, row, "windExtra", wind);
    } else if (q.is("PushBackModel")) {
        try out.put(a, row, "push", .{ .distance = q.value("pushAmount"), .tag = q.value("tag"), .damage = q.value("onlyIfDamaged"), .multipliers = .{ .Moab = q.value("multiplierMOAB"), .Bfb = q.value("multiplierBFB"), .Ddt = q.value("multiplierDDT"), .Zomg = q.value("multiplierZOMG") } });
    } else if (q.is("TravelStraitSlowdownModel")) {
        const reduction = if (q.truth("canReducePierce")) try q.number("startingPierce") - try q.number("endPierce") else 0;
        try out.put(a, row, "slowdown", .{ .minimum = q.value("minSpeed"), .decrease = q.value("slowdownSpeed"), .distance = q.value("maxDistance"), .reduction = out.integral(reduction) });
    } else if (q.is("DamageImmunityBypassModel")) {
        const v = q.value("properties");
        if (v.is("None") or v.is("Frozen")) try out.put(a, row, "bypass", if (v.is("Frozen")) @as(u32, 16) else 0);
    } else if (q.is("CollideReducePierceForBloonStateModel")) {
        try out.put(a, row, "statePierce", .{ .states = try q.values("bloonStates"), .threshold = q.value("percentChanceOfPierceReduce"), .amount = q.value("extraPierce") });
    } else if (q.is("CollideExtraPierceReductionModel")) {
        const ignore = try p.behavior("IgnoreInsufficientPierceModel") != null;
        // CollideExtraPierceReduction.Collide (fc2740) iterates the
        // parsed tags. An empty list has no matching element.
        const tags = try csv(a, q.text("bloonTag") catch "");
        try out.append(a, row, "extraPierce", .{ .tags = tags, .amount = if (tags.len == 0) @as(graph.Value, .{ .int = 0 }) else q.value("extraAmount"), .destroy = !ignore and q.truth("destroyProjectileIfPierceNotEnough") });
    } else if (q.is("IncreaseBloonWorthWithTierModel") and try p.behavior("StripChildrenModel") != null) {
        try out.put(a, row, "trojan", q.value("cashPerTier"));
    } else if (q.is("HeatItUpDamageBuffModel")) {
        try out.put(a, row, "heatBuff", try heat(a, p, q));
    } else if (q.is("BloonSlapModel")) {
        try out.put(a, row, "extraPierce", .{.{ .tags = [_]Text{"Ceramic"}, .amount = out.integral(try q.number("valueForCeramicBloons") - 1) }});
    } else if (q.is("DelayBloonChildrenSpawningModel")) {
        try out.put(a, row, "holdFrames", try q.frames("lifespan"));
    } else if (q.is("RemoveMutatorsFromBloonModel")) {
        // Projectile.CollideBloon (fb0f30) visits every behavior in pass
        // order. RemoveMutatorsFromBloon.Collide (ffc5c0) removes both lists.
        if (!row.has("removeMutators")) try out.put(a, row, "removeMutators", out.array(a));
        const removed = try out.field(row, "removeMutators");
        for ([_]Text{ "keys", "mutatorIdList" }) |field| {
            for (try q.values(field)) |v| try out.add(a, removed, v);
        }
    } else if (q.is("AddToScrapperModel")) {
        try out.put(a, row, "scrapper", .{ .ignore = try csv(a, q.text("ignoreTags") catch ""), .scrap = q.value("isScrapMode"), .perLayer = q.value("scrapPerLayer"), .onDamage = q.value("giveScrapOnDamage") });
    } else if (q.is("DistributeToChildrenBloonModifierModel")) {
        try out.put(a, row, "forceCarry", try q.values("bloonTags"));
    } else if (q.is("DamagePercentOfMaxModel")) {
        try out.put(a, row, "healthDamage", .{ q.value("percent"), try q.values("tags"), q.value("damageBloonsOffscreenOnly") });
    } else if (q.is("ScrapProjectileModel")) {
        try out.put(a, row, "scrapShot", .{ q.value("rbeThreshold"), q.value("radiusPerRBE"), q.value("damagePerRBE"), q.value("instaKillHpThreshold"), try q.values("instaKillTagFilterArray"), q.value("preLoadedScrap") });
    } else if (q.is("RandomRangeTravelStraitModel")) {
        try out.put(a, row, "randomRange", .{ q.value("minRange"), q.value("maxRange"), q.value("speed") });
    } else if (q.is("ArriveAtTargetModel") and (q.truth("stopOnTargetReached") or q.truth("expireOnArrival"))) {
        try out.put(a, row, "arrival", .{ .samples = try q.values("curveSamples"), .speed = q.value("altSpeed"), .above = q.value("positionAboveMoabTypes"), .collide = !q.truth("filterCollisionWhileMoving"), .follow = q.value("keepUpdatingTargetPos"), .rotate = q.value("rotateToTarget"), .time = q.value("timeToTake"), .expire = q.value("expireOnArrival") });
        if (try p.behavior("HeightOffsetProjectileModel")) |height| {
            try out.put(a, try out.field(row, "arrival"), "heights", try height.values("samples"));
        }
    } else if (q.is("AcidPoolModel")) {
        try out.put(a, row, "pool", .{ try q.frames("lifespan"), try q.frames("lifespanIfMisses"), q.value("radiusIfMisses"), out.integral(try q.number("pierce")) });
    } else if (q.is("ClearHitBloonsModel")) {
        try out.put(a, row, "clearHits", try q.frames("interval"));
    } else if (q.is("DamageModifierForCashAmountModel")) {
        try out.append(a, row, "cashScale", .{ q.value("cashThreshold"), q.value("stackId"), q.value("damageMultiplier"), q.value("damageAdditive") });
    }
}
