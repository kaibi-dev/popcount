//! Resolve a projectile tree into the input used by the indexed attack builder.
//! This is also the validation boundary for raw observer weapon exports.
const std = @import("std");
const out = @import("output.zig");
const kinds = @import("behaviors.zig");
const member = kinds.member;
const truth = out.truth;
const Text = out.Text;
const Node = out.Node;
const Allocator = std.mem.Allocator;

fn count(list: Node, kind: Text, field: ?Text) !usize {
    var n: usize = 0;
    for (try list.list()) |item| {
        const v = if (field) |k| item.get(k) else item;
        if (v.is(kind)) n += 1;
    }
    return n;
}

fn checkBehaviors(w: Node) !void {
    const list = w.get("behaviors");
    var modifiers: usize = 0;
    var seek = false;
    for (try list.list()) |name| {
        const key = try name.string();
        if (member(&.{ "TrackTargetModel", "TrackTargetWithinTimeModel", "AdoraTrackTargetModel", "TrackTargetAfterDelayModel" }, key)) seek = true;
        if (member(&kinds.damage, key)) modifiers += 1;
        if (std.mem.eql(u8, key, "KnockBloonOutOfBoundsModel") and truth(w.get("knockSpeed"))) continue;
        if (std.mem.eql(u8, key, "CreateTowerModel") and (w.get("ward").exists() or w.get("carrier").exists())) continue;
        if (kinds.output(key)) |field| {
            if (!w.get(field).exists()) return error.MissingProjectileBehavior;
        } else if (!member(&kinds.base, key) and !member(&kinds.damage, key) and !member(&kinds.proxy, key) and !member(&kinds.mutation, key) and !member(&kinds.trigger, key)) return error.UnknownProjectileBehavior;
    }
    if (modifiers != (try w.items("modifiers")).len or seek != truth(w.get("seek")) or
        truth(w.get("curve")) != try list.hasString("FollowPathModel")) return error.IncompleteProjectile;
    if (try list.hasString("RemoveBloonModifiersModel")) {
        const cleanse = w.get("cleanse");
        if (cleanse.v != .object and cleanse.v != .array) return error.UnsupportedCleanse;
    }
    if (w.has("collisionFilter")) {
        if (!w.get("collisionFilter").exists() and try w.value(bool, "collidable", true)) return error.InvalidCollisionFilter;
    } else for (try w.items("filters")) |filter| {
        if (!filter.is("FilterInvisibleModel") and !filter.is("FilterAllExceptTargetModel")) return error.InvalidCollisionFilter;
    }
    for (kinds.trigger) |key| {
        if (std.mem.eql(u8, key, "ScaleProjectileOverTimeModel") and !truth(w.get("split"))) continue;
        if (try count(list, key, null) != try count(w.get("triggers"), key, "kind")) return error.IncompleteTrigger;
    }
    for (kinds.mutation) |key| if (try count(list, key, null) != try count(w.get("mutations"), key, "kind")) return error.IncompleteMutation;
}

fn checkEmission(w: Node) !void {
    const e = w.get("emission");
    const salvo = w.get("salvo");
    const artillery = e.is("RandomTargetSpreadModel") and salvo.has("dispersion");
    const list = w.get("behaviors");
    if (!try w.value(bool, "collidable", true) and !truth(w.get("atTarget")) and !truth(w.get("lightning"))) {
        const arrival = truth(w.get("arrival"));
        const land = (truth(w.get("mixture")) or truth(w.get("sentry"))) and arrival;
        const expire = try list.hasString("CreateProjectileOnExpireModel") and truth(w.get("ageFrames"));
        const exhaust = (try list.hasString("CreateProjectileOnExhaustFractionModel") or try list.hasString("CreateDistanceProjectileOnExhaustFractionModel")) and
            (artillery or arrival or truth(w.get("randomRange")) or truth(w.get("fall")) or truth(w.get("ageFrames")));
        const timed = try list.hasString("CreateProjectileOnIntervalModel") and truth(w.get("ageFrames"));
        if (!land and !expire and !exhaust and !timed and !truth(w.get("launcherOnly"))) return error.NoProjectileCollision;
    }
    if (!member(&kinds.emission, try e.string()) or
        e.is("EmissionClosestOffsetModel") and !truth(salvo.get("closestMarker")) or
        e.is("EmissionOverTimeModel") and !truth(salvo.get("delayed")) or
        e.is("MultiInstantEmissionModel") and !(truth(w.get("multiInstant")) and truth(w.get("vineLimit"))) or
        e.is("LineProjectileEmissionModel") and !truth(salvo.get("line")) or
        e.is("ParallelEmissionModel") and !truth(salvo.get("parallel")) or
        e.is("RandomTargetSpreadModel") and !artillery or
        (e.is("RandomEmissionModel") or e.is("RandomArcEmissionModel")) and !truth(salvo.get("spread")) or
        e.is("EmissionWithOffsetsModel") and !salvo.exists()) return error.UnknownEmission;
    if (try w.value(f32, "pierce", 0) <= 0) return error.ZeroPierce;
}

fn nested(a: Allocator, w: *Node, depth: u8) anyerror!void {
    if (truth(w.get("sky"))) {
        var stages = out.array(a);
        for (try w.items("sky")) |stage| {
            var row = try out.copy(a, stage);
            for ([_]Text{ "arrow", "vacuum", "shard", "bolt", "patch", "explosion" }) |key| {
                if (stage.has(key)) try out.put(a, &row, key, try resolve(a, stage.get(key), depth + 1));
            }
            try out.add(a, &stages, row);
        }
        try out.put(a, w, "sky", stages);
    }
    if (truth(w.get("shark"))) {
        var shark = try out.copy(a, w.get("shark"));
        try out.put(a, &shark, "thrash", try resolve(a, shark.get("thrash"), depth + 1));
        try out.put(a, w, "shark", shark);
    }
    if (w.get("rime").exists()) {
        var spec = try out.copy(a, w.get("rime"));
        try out.put(a, &spec, "burst", try resolve(a, spec.get("burst"), depth + 1));
        try out.put(a, w, "rime", spec);
    }
    const zombie = w.get("zombie");
    if (zombie.exists()) try out.put(a, w, "zombie", .{ .cost = zombie.get("cost"), .shot = try resolve(a, zombie.get("shot"), depth + 1) });
    const psi = w.get("psi");
    if (psi.get("resonance").exists()) {
        var spec = try out.copy(a, psi);
        try out.put(a, &spec, "resonance", try resolve(a, psi.get("resonance"), depth + 1));
        try out.put(a, w, "psi", spec);
    }
    var triggers = out.array(a);
    for (try w.items("triggers")) |source| {
        if (!member(&kinds.trigger, try source.str("kind")) or try source.read(u32, "every") == 0 or try source.read(u32, "count") == 0) return error.InvalidTrigger;
        var effect = try out.copy(a, source);
        var child = try resolve(a, source.get("shot"), depth + 1);
        if (child.get("salvo").nonempty()) try out.update(a, &child, child.get("salvo"));
        if (child.get("line").nonempty()) {
            var line = try out.copy(a, child.get("line"));
            for ([_]Text{ "first", "end" }) |key| if (line.has(key)) {
                try out.put(a, &line, key, try resolve(a, line.get(key), depth + 1));
            };
            try out.put(a, &child, "line", line);
        }
        if (effect.get("intervalRate").is("raw")) {
            const delay = try source.read(f32, "cooldown") * @min(1, try w.read(f32, "rate"));
            try out.extend(a, &effect, .{ .cooldown = @as(i32, @intFromFloat(delay)), .initialInterval = source.get("cooldown") });
        }
        try out.put(a, &effect, "shot", child);
        try out.add(a, &triggers, effect);
    }
    var mutations = out.array(a);
    for (try w.items("mutations")) |source| {
        var mutation = source;
        if (source.get("haunt").exists()) {
            mutation = try out.copy(a, source);
            var haunt = try out.copy(a, source.get("haunt"));
            try out.put(a, &haunt, "shot", try resolve(a, haunt.get("shot"), depth + 1));
            try out.put(a, &mutation, "haunt", haunt);
        }
        if (source.get("attached").nonempty()) {
            mutation = try out.copy(a, source);
            var attached = try out.copy(a, source.get("attached"));
            try out.put(a, &attached, "shot", try resolve(a, attached.get("shot"), depth + 1));
            try out.put(a, &mutation, "attached", attached);
        }
        try out.add(a, &mutations, mutation);
    }
    try out.extend(a, w, .{ .triggers = triggers, .mutations = mutations });
}

pub fn resolve(a: Allocator, raw: Node, depth: u8) anyerror!Node {
    if (depth > 12 or (raw.has("projectile") and !truth(raw.get("projectile")))) return error.InvalidProjectile;
    var w = try out.copy(a, raw);
    const list = w.get("behaviors");
    if (w.get("emission").is("InstantDamageEmissionModel") and try list.hasString("CreateProjectileOnExpireModel") and
        !try w.value(bool, "collidable", true) and truth(w.get("ageFrames")))
    {
        try out.extend(a, &w, .{ .emission = "SingleEmissionModel", .atTarget = true });
    }
    // A zero-pierce wrapper such as BasePlusLightning has no collision
    // pass. Both exhaust emissions are due at the first projectile update.
    if (try w.value(f32, "pierce", 0) == 0 and !try w.value(bool, "collidable", true) and
        try list.hasString("CreateProjectileOnExhaustFractionModel") and !w.get("ageFrames").exists() and !truth(w.get("projectileSpeed")))
    {
        try out.extend(a, &w, .{ .pierce = 1, .ageFrames = 1, .launcherOnly = true });
    }
    // A tentacle's non-colliding Instant wrapper uses pierce 0 on
    // alternate arms. Keep the timed child's first Process event.
    if (try w.value(f32, "pierce", 0) == 0 and !try w.value(bool, "collidable", true) and
        try list.hasString("InstantModel") and try list.hasString("CreateProjectileOnIntervalModel"))
    {
        try out.extend(a, &w, .{ .pierce = 1, .launcherOnly = true });
    }
    if (!try w.value(bool, "collidable", true) and try list.hasString("InstantModel") and try list.hasString("CreateProjectileOnIntervalModel")) try out.put(a, &w, "atTarget", true);
    // TravelStrait's NaN lifetime converts to INT_MIN. The stationary
    // launcher exhausts on its first Process turn.
    if (w.has("carrier")) try out.extend(a, &w, .{ .pierce = @max(1, try w.read(f32, "pierce")), .launcherOnly = true, .ageFrames = @max(1, try w.read(i32, "lifespanFrames")) });
    try checkEmission(w);
    try checkBehaviors(w);
    try nested(a, &w, depth);
    const damage = try w.value(u32, "damage", 0);
    if (damage == 0 and !w.get("trojan").exists()) {
        for ([_]Text{ "triggers", "mutations", "shark", "scrapper", "removeMutators", "cleanse", "wind", "push", "morph", "mixture", "sentry", "trap", "ward", "carrier", "psi", "rime", "knockSpeed" }) |name| {
            if (truth(w.get(name))) break;
        } else return error.InertProjectile;
    }
    // Instant.Process (fe79d0) moves a live projectile. Only an actual
    // InstantDamageEmission (f33870) schedules a direct hit on emission.
    const instant = w.get("emission").is("InstantDamageEmissionModel");
    const follows = try list.hasString("InstantModel") and try w.get("filters").hasString("FilterAllExceptTargetModel");
    const moving = truth(w.get("projectileSpeed"));
    const arrival = w.get("arrival");
    const stationary = !moving and !instant and (follows or w.get("ageFrames").exists() or truth(w.get("lightning")) or
        (truth(arrival) and (truth(arrival.get("expire")) or truth(w.get("trap")))) or
        (truth(w.get("fall")) and truth(try w.get("fall").at(2))));
    const age = stationary or (instant and truth(w.get("bounce")));
    var lifetime = try w.read(?i32, if (age) "ageFrames" else "lifespanFrames");
    if (stationary) lifetime = @max(1, lifetime orelse std.math.maxInt(i32));
    const travel = w.get("randomRange");
    if (travel.nonempty()) {
        const time = try (try travel.at(1)).number(f64) / try (try travel.at(2)).number(f64);
        if (!std.math.isFinite(time) or time > 1e7 or time < 0) return error.InvalidTravelTime;
        lifetime = @max(1, @as(i32, @intFromFloat(time * 60 + 0.5)));
    }
    if (!instant and ((!moving and !stationary) or (lifetime orelse 0) <= 0)) return error.InvalidLifetime;
    if (instant) try out.put(a, &w, "emission", "InstantDamageEmissionModel");
    try out.extend(a, &w, .{ .damage = damage, .immune = try w.value(i32, "immune", 0) & ~try w.value(i32, "bypass", 0), .distribute = damage == 0 or try w.flag("distribute"), .passImmune = truth(w.get("passImmune")) and !try list.hasString("DestroyWhenHitImmuneModel"), .ignoreMultipliers = truth(w.get("ignoreMultipliers")), .camo = !truth(w.get("invisible")), .stationary = stationary, .lifespanFrames = lifetime, .projectileRadius = w.get("radius") });
    return w;
}
