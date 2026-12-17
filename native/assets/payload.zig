//! Model fields and behavior lists for one projectile. Apply behavior
//! precedence explicitly where multiple models can supply the same value.
const std = @import("std");
const graph = @import("graph.zig");
const out = @import("output.zig");
const flight = @import("flight.zig");
const kinds = @import("behaviors.zig");
const filter = @import("filters.zig");
const mutations = @import("mutations.zig");
const emission = @import("emission.zig");
const Compiler = @import("compiler.zig").Compiler;
const Record = graph.Record;
const Node = out.Node;
const per_frame: f32 = 1.0 / 60.0;

pub fn describe(c: *const Compiler, p: Record, depth: u8) !Node {
    const a = c.a;
    var row = out.object();
    if (p.value("id").is("SeaMineSeeking")) try out.put(a, &row, "seekingMine", true);
    var effects = out.array(a);
    var triggers = out.array(a);
    var modifiers = out.array(a);
    var it = try p.list();
    while (try it.next()) |b| {
        try flight.apply(c, &row, p, b, depth);
        if (b.is("KnockBloonOutOfBoundsModel")) try out.put(a, &row, "knockSpeed", b.value("bloonTravelSpeed"));
        if (b.is("SpawnZombieOnBloonDestroyedModel")) {
            try out.put(a, &row, "zombie", .{
                .cost = b.value("graveyardManaCost"),
                .shot = try c.shot(try b.require("zombieProjectile"), try b.child("singleEmissionModel"), depth + 1),
            });
        }
        if (b.is("BuffAttackSpeedOnDamageWithFiltersModel")) {
            const mark = try p.behavior("AddBehaviorToSingleBloonModel") orelse return error.MissingMark;
            if (!b.truth("firstHitOnly") or !b.truth("removeBuffOnFailedFilter") or !b.truth("isBuffInfinite") or !b.value("bloonMutatorId").is(try mark.text("mutationId"))) return error.UnsupportedBuff;
            try out.put(a, &row, "focusRate", b.value("attackSpeedBuff"));
        }
        if (kinds.member(&kinds.damage, b.kind())) try out.add(a, &modifiers, try filter.modifier(a, b));
        const trigger = try emission.trigger(c, b, depth);
        if (trigger.exists()) try out.add(a, &triggers, trigger);
    }
    // Projectile (fb3880) walks the model's pass array first. Keep the
    // original order within each pass, including equal-priority mutators.
    const passes = try p.values("collisionPasses");
    for (0..@max(1, passes.len)) |i| {
        const pass = if (passes.len == 0) null else try passes[i].integer();
        var behaviors = try p.list();
        while (try behaviors.next()) |b| {
            if (pass) |expected| {
                const actual = if (b.has("collisionPass")) try b.int("collisionPass") else 0;
                if (actual != expected) continue;
            }
            const effect = try mutations.describe(c, p, b, depth);
            if (effect.exists()) try out.add(a, &effects, effect);
        }
    }
    const travel = try p.behavior("TravelAlongPathModel") orelse try p.behavior("TravelStraitModel") orelse
        try p.behavior("TravelStraitSlowdownModel") orelse try p.behavior("TravelCurvyModel");
    const curve = try p.behavior("FollowPathModel");
    const variable = try p.behavior("RandomRangeTravelStraitModel");
    const pursuit = try p.behavior("AdoraTrackTargetModel") orelse try p.behavior("SilasTrackTargetModel") orelse try p.behavior("TrackTargetAfterDelayModel");
    if (p.truth("ignorePierceExhaustion")) try out.put(a, &row, "keepEmpty", true);
    if (curve != null and travel != null and !curve.?.truth("destroyAtEndOfPath")) try out.put(a, &row, "curveStep", try curve.?.number("speed") * per_frame);
    const ring = try p.behavior("DamageInRingRadiusModel");
    if (ring) |q| try out.put(a, &row, "innerRing", q.value("innerRingRadius"));
    const damage = ring orelse try p.behavior("DamageModel");
    if (damage) |m| if (@import("source.zig").contains(m.name(), "FirstStrike")) {
        try out.put(a, &row, "firstStrike", true);
    };
    const random_age = try p.behavior("AgeRandomModel");
    const age = try p.behavior("AgeModel") orelse random_age;
    var frames: ?i32 = null;
    if (age) |q| {
        try out.extend(a, &row, .{ .persistRounds = @max(0, try q.int("rounds")), .absoluteAge = !q.truth("useRoundTime") });
        const time = try q.number("lifespan");
        if (time >= 0) {
            const ticks = @import("../catalog/model.zig").roundEven(time * 60);
            frames = if (ticks >= 2147483648.0) @import("std").math.maxInt(i32) else @intFromFloat(ticks);
        }
    }
    if (random_age) |q| {
        frames = try q.frames("maxLifespan");
        try out.put(a, &row, "randomAge", .{ try q.frames("minLifespan"), frames });
    }
    const invisible = try p.find("filters", "FilterInvisibleModel");
    const source = travel orelse curve orelse variable;
    // TravelStrait and AdoraTrackTarget coexist on homing Ace darts.
    // The latter has its own velocity and expiration, held in seek.pursuit.
    const speed = if (source) |q| q.value("speed") else if (pursuit) |q| q.value("maximumSpeed") else graph.Value.none;
    const step: ?f32 = if (travel) |q| try q.number("speed") * per_frame else if (pursuit) |q| try q.number("maximumSpeed") * per_frame else null;
    const lifetime: ?i32 = if (travel) |q| out.ticks(try q.number("lifespan"), 0.5) else if (pursuit) |q| try q.frames("lifespan") else if (curve != null) frames else null;
    try out.extend(a, &row, .{
        .projectile = p.name(),
        .radius = p.value("radius"),
        .pierce = p.value("pierce"),
        .maxPierce = p.value("maxPierce"),
        .pointCollision = p.value("usePointCollisionWithBloons"),
        .interval = try p.frames("checkCollisionInterval"),
        .curve = try flight.curve(a, curve),
        .seek = try flight.seek(a, p),
        .cleanse = try flight.cleanse(a, p),
        .projectileSpeed = speed,
        // Carrier launchers use NaN as a sentinel. Preserve their native
        // frame conversion separately, and keep the exported JSON finite.
        .lifespan = if (travel != null and std.math.isFinite(try travel.?.number("lifespan"))) travel.?.value("lifespan") else null,
        .speedFrames = step,
        .lifespanFrames = lifetime,
        .mutations = effects,
        .collisionFilter = try filter.describe(a, p, .{ .damage = damage }),
        .ageFrames = frames,
        .triggers = triggers,
        .collidable = p.value("canCollideWithBloons"),
        .dontUseCollisionChecker = p.truth("dontUseCollisionChecker"),
        .damage = if (damage) |q| out.integral(try q.number("damage")) else null,
        .distribute = if (damage) |q| q.value("distributeToChildren") else null,
        .overrideDistribution = damage != null and damage.?.truth("overrideDistributeBlocker"),
        .maxDamage = if (damage) |q| q.value("maxDamage") else null,
        .ignoreMultipliers = if (damage) |q| q.value("ignoreDamageMultipliers") else null,
        .modifiers = modifiers,
        .immune = if (damage) |q| q.value("immuneBloonProperties") else null,
        .passImmune = if (damage) |q| q.value("ignoreImmunityDestroy") else null,
        .filters = try out.kinds(a, p, "filters"),
        .invisible = if (invisible) |q| q.value("isActive") else null,
        .behaviors = try out.kinds(a, p, "behaviors"),
        .ignoreBlockers = p.value("ignoreBlockers"),
        .collisionNeedsSight = p.value("canCollisionBeBlockedByMapLos"),
        .vsBlockerRadius = p.value("vsBlockerRadius"),
    });
    if (damage) |q| {
        if (try q.int("immuneBloonPropertiesOriginal") != try q.int("immuneBloonProperties"))
            try out.put(a, &row, "originalImmune", q.value("immuneBloonPropertiesOriginal"));
    }
    return row;
}
