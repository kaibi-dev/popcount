//! Emission angles and secondary projectile triggers.
const std = @import("std");
const graph = @import("graph.zig");
const out = @import("output.zig");
const kinds = @import("behaviors.zig");
const Compiler = @import("compiler.zig").Compiler;
const Record = graph.Record;
const Text = out.Text;
const Node = out.Node;
const Allocator = std.mem.Allocator;

pub fn arc(a: Allocator, row: *Node, model: ?Record) !void {
    if (model) |e| {
        if (e.is("AdoraEmissionModel")) {
            const count = try e.int("count");
            const step = try e.number("angleBetween");
            const angle = step * @as(f32, @floatFromInt(count - 1));
            return out.extend(a, row, .{ .arcCount = count, .angle = angle, .offset = angle * 0.5, .slice = step });
        }
        if (e.is("ArcEmissionModel") or e.is("RandomArcEmissionModel")) {
            if (e.is("ArcEmissionModel") and e.truth("useAirUnitRotation")) try out.put(a, row, "useAirUnitRotation", true);
            const count = try e.int("Count");
            const angle = try e.number("angle");
            const steps = if (@abs(angle - 360) <= 0.01) count else count - 1;
            const slice = if (count > 1) angle / @as(f32, @floatFromInt(steps)) else 0;
            return out.extend(a, row, .{ .arcCount = count, .angle = angle, .offset = if (count > 1) angle * 0.5 else 0, .slice = slice, .rotationOffset = e.value("offset") });
        }
    }
    return out.extend(a, row, .{ .arcCount = null, .angle = null, .offset = null, .slice = null });
}

pub fn spread(a: Allocator, e: Record, offset: ?Record) !Node {
    const fan = e.is("RandomArcEmissionModel");
    var info = try out.node(a, .{ .arc = fan, .angle = e.value(if (fan) "randomAngle" else "angle"), .start = e.value("startOffset"), .jitter = if (offset) |v| v.value("range") else null, .offset = if (offset) |v| v.value("angleOffset") else graph.Value{ .int = 0 } });
    if (fan) return out.node(a, .{ .spread = info });
    try out.put(a, &info, "eject", e.value("ejectPointRandomness"));
    if (try e.flag("useSpeedMultiplier")) try out.put(a, &info, "speed", .{ e.value("speedMultiplierMin"), e.value("speedMultiplierMax") });
    return out.node(a, .{ .arcCount = e.value("count"), .spread = info });
}

pub fn trigger(c: *const Compiler, q: Record, depth: u8) !Node {
    if (depth > 3 or !kinds.member(&kinds.trigger, q.kind())) return .{};
    if (q.is("DestroyWhenCollidingWithModel")) return out.node(c.a, .{
        .kind = q.kind(),
        .minimum = q.value("collisionCount"),
        .every = 1,
        .count = 1,
        .destroy = true,
        .cooldown = 0,
        .shot = try c.shot(try q.require("subProjectile"), try q.child("projectileEmission"), depth + 1),
    });
    const timed = q.is("CreateProjectileOnIntervalModel");
    const search = timed and try q.flag("onlyIfHasTarget");
    // A one-shot zero interval is emitted on the first Process call.
    // Repeating interval zero would never advance.
    if (timed and try q.int("intervalFrames") < @as(i32, if (q.truth("onlyEmitOnce")) 0 else 1)) return .{};
    if (search) {
        const mode = (try q.value("targetType").pair())[0];
        if ((!mode.is("Random") and !mode.is("")) or try q.number("range") <= 0) return .{};
    }
    const child = try q.child(if (q.is("ScaleProjectileOverTimeModel")) "bonusProjectileModel" else "projectile") orelse return .{};
    const e = try q.child("emission") orelse return .{};
    if (q.truth("useChance") or q.truth("destroyProjectile") and !q.is("CreateProjectileOnExhaustPierceModel")) return .{};
    if (search and (!e.is("SingleEmissionModel") or try child.behavior("LightningModel") == null)) return .{};
    const contact = q.is("CreateProjectileOnContactModel");
    const damage = q.is("EmitOnDamageModel");
    const repeat = contact or damage or timed and !q.truth("onlyEmitOnce");
    const at = if (contact) !q.truth("dontCreateAtBloon") else damage or q.truth("useBloonPosition");
    const delay = if (timed) try q.int("intervalFrames") else if (damage) try q.frames("cooldown") else try q.fallback("minimumTimeDifferenceInFrames", .{ .int = 0 }).integer();
    var salvo = if (e.is("RandomEmissionModel") or e.is("RandomArcEmissionModel")) try spread(c.a, e, null) else out.object();
    if (e.is("LineProjectileEmissionModel")) try out.put(c.a, &salvo, "line", try beam(c, e));
    const track_exhaust = q.is("CreateProjectilesOnTrackOnExhaustFractionModel");
    if (track_exhaust and (try q.number("fraction") != 1 or try q.number("durationfraction") >= 0 or q.truth("canCreateInBetweenRounds"))) return .{};
    const path = e.is("EmissionAtClosestPathSegmentModel");
    const split = if (path) try out.node(c.a, .{ .count = e.value("count"), .spacing = e.value("spacing") }) else Node{};
    var shot = try c.shot(child, if (path) null else e, depth + 1);
    try out.put(c.a, &shot, "salvo", salvo);
    const rate: ?Text = if (timed and q.truth("isBuffedByRate")) if (q.truth("useRawWeaponRate")) "raw" else "buff" else null;
    const zero = graph.Value{ .int = 0 };
    return out.node(c.a, .{ .kind = q.kind(), .destroy = q.truth("destroyProjectile"), .atBloon = at, .passHits = q.truth("passOnCollidedWith"), .collideTarget = q.truth("collideOnSubProjectile"), .searchRange = if (search) q.value("range") else zero, .scatterRadius = if (timed) q.value("range") else zero, .trackRange = if (track_exhaust or q.is("CreateProjectilesOnTrackOnExpireModel")) q.fallback("range", zero) else zero, .useTargetPosition = q.truth("useTargetPosition"), .fraction = q.fallback("fraction", .{ .int = 1 }), .duration = q.fallback("durationfraction", .{ .int = -1 }), .distance = q.value("distanceInterval"), .perInterval = q.value("piercePerInterval"), .radiusChange = q.value("radiusPerInterval"), .directContact = q.truth("passOnDirectionToContact"), .useRotation = q.truth("useRotation") or e.truth("useProjectileRotation") or e.truth("useTowerRotation") or damage and salvo.nonempty(), .every = out.integral(try q.fallback("pierceInterval", .{ .int = 1 }).number()), .count = if (track_exhaust) q.value("amtOfEmissions") else q.fallback("count", .{ .int = if (repeat) std.math.maxInt(i32) else 1 }), .cooldown = delay, .intervalRate = rate, .splitRail = split, .shot = shot });
}

fn markers(a: Allocator, e: Record, field: Text) !Node {
    var result = out.array(a);
    var it = try e.children(field);
    while (try it.next()) |q| try out.add(a, &result, .{ q.value("ejectX"), q.value("ejectY"), q.value("ejectZ") });
    return result;
}

fn beam(c: *const Compiler, e: Record) !Node {
    const zero = graph.Value{ .int = 0 };
    var row = try out.node(c.a, .{
        .toTarget = e.value("useTargetAsEndPoint"),
        .towerRotation = e.truth("useTowerRotation"),
        .speed = if (e.truth("useLengthSpeed")) e.value("lengthPerFrame") else zero,
        .length = if (e.truth("emitFromTarget")) e.value("emitFromTargetLength") else zero,
        .through = e.value("ignoreBlockers"),
        .shared = e.value("endProjectileSharesPierce"),
    });
    for ([_]Text{ "first", "end" }, [_]Text{ "projectileInitialHitModel", "projectileAtEndModel" }) |key, name| {
        if (try e.child(name)) |p| {
            var shot = try c.projectile(p, 1);
            try out.put(c.a, &shot, "emission", "SingleEmissionModel");
            try out.put(c.a, &row, key, shot);
        }
    }
    return row;
}

pub fn sequence(c: *const Compiler, w: Record, model: ?Record) !Node {
    const a = c.a;
    var result = out.object();
    var actions = try w.list();
    while (try actions.next()) |q| {
        if (q.is("FireAlternateWeaponModel")) try out.put(a, &result, "enables", q.value("weaponId"));
        if (q.is("FireWhenAlternateWeaponIsReadyModel")) try out.put(a, &result, "requires", q.value("weaponId"));
        if (q.is("CheckAirUnitOverTrackModel")) try out.put(a, &result, "overTrack", true);
        if (q.is("FilterTargetAngleFilterModel")) try out.extend(a, &result, .{ .view = q.value("fieldOfView"), .viewOffset = q.value("baseTowerRotationOffset"), .viewRefresh = q.value("minTimeBetweenFilterTargetsFrames") });
    }
    if (try w.behavior("BurstWeaponBehaviorModel") orelse try w.behavior("BurstWeaponIncreasingArcBehaviorModel")) |burst| {
        if (burst.has("angleIncreases")) try out.put(a, &result, "burstAngles", try burst.values("angleIncreases"));
        if (try burst.int("intervalFrames") <= 0) return .{};
        try out.extend(a, &result, .{ .burst = burst.value("count"), .burstInterval = burst.value("intervalFrames") });
    }
    const e = model orelse return result;
    if (e.is("SingleEmmisionTowardsTargetModel")) {
        try out.extend(a, &result, .{ .aimAtBloon = true, .postBearing = e.value("offset") });
    } else if (e.is("EmissionOverTimeModel")) {
        try out.put(a, &result, "delayed", .{ e.value("count"), try e.frames("timeBetween"), try e.frames("initialFireDelay") });
    } else if (e.is("LineProjectileEmissionModel")) {
        try out.put(a, &result, "line", try beam(c, e));
    } else if (e.is("ParallelEmissionModel") and !e.truth("linear")) {
        const count = try e.int("count");
        const step = if (count > 1) try e.number("spreadLength") / @as(f32, @floatFromInt(count - 1)) else 0;
        try out.extend(a, &result, .{ .arcCount = count, .parallel = .{ e.value("offsetStart"), step, e.value("yOffset") } });
    } else if (e.is("RandomTargetSpreadModel")) {
        try out.put(a, &result, "dispersion", e.value("spread"));
        if (e.truth("throwMarkerOffsets")) try out.put(a, &result, "markers", try markers(a, e, "throwMarkerOffsets"));
    }
    var it = try e.list();
    while (try it.next()) |q| {
        if (q.is("EmissionRotationOffBloonDirectionModel")) {
            try out.put(a, &result, "aimAtBloon", !q.truth("dontSetAfterEmit"));
        } else if (q.is("EmissionCamoIfTargetIsCamoModel")) {
            try out.put(a, &result, "inheritCamo", true);
        } else if (q.is("EmissionRotationOffProjectileDirectionModel")) {
            continue;
        } else if (e.is("EmissionWithOffsetsModel")) {
            return .{};
        } else if (q.is("EmissionArcRotationOffTowerDirectionModel")) {
            try out.put(a, &result, "postBearing", q.value("offsetRotation"));
        } else if (q.any(&.{ "EmissionRotationOffTowerDirectionModel", "EmissionArcRotationOffDisplayDirectionModel", "EmissionRotationOffDisplayModel", "EmissionRotationOffDisplayOnEmitModel" })) {
            if (q.is("EmissionRotationOffDisplayOnEmitModel")) try out.put(a, &result, "displayOnEmit", true);
            try out.put(a, &result, "bearing", q.value("offsetRotation"));
        } else if (q.is("AcidPoolEmissionModel")) {
            try out.put(a, &result, "poolEvery", @max(1, try q.int("alwaysPoolOnCount")));
        } else return .{};
    }
    if (e.is("RandomArcEmissionModel") or e.is("RandomEmissionModel")) {
        if (e.truth("useMainAttackRotation")) try out.put(a, &result, "mainRotation", true);
        try out.update(a, &result, try spread(a, e, try w.behavior("OffsetModel")));
    }
    if (e.is("ArcEmissionModel")) {
        if (try w.behavior("OffsetModel")) |o| try out.put(a, &result, "spread", .{ .plain = true, .arc = false, .angle = 0, .start = 0, .jitter = o.value("range"), .offset = o.value("angleOffset") });
    }
    if (e.is("EmissionClosestOffsetModel")) {
        const points = try markers(a, e, "throwMarkerOffsetModels");
        if (!points.nonempty()) return .{};
        try out.extend(a, &result, .{ .closestMarker = true, .markers = points });
    }
    if (e.is("EmissionWithOffsetsModel")) {
        const count = try e.int("projectileCount");
        const multi = count > 1 and e.truth("spreadProjectilesAcrossMarkers");
        if (!multi and count != 1) return .{};
        const points = try markers(a, e, "throwMarkerOffsetModels");
        if (multi and (try points.list()).len != count) return .{};
        try out.extend(a, &result, .{ .arcCount = count, .spreadMarkers = multi, .rotationCone = e.value("randomRotationCone"), .markers = points, .inheritCamo = try result.flag("inheritCamo") });
    }
    return result;
}
