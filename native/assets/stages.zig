//! Staged Skywarden effects and the handler's latched aquatic projectile.
const std = @import("std");
const graph = @import("graph.zig");
const out = @import("output.zig");
const Compiler = @import("compiler.zig").Compiler;
const Record = graph.Record;
const Text = out.Text;
const Node = out.Node;

fn child(c: *const Compiler, q: Record, key: Text, emission: Text, depth: u8) !Node {
    if (depth >= 4) return error.RecursiveProjectile;
    const p = try q.require(key);
    const e = try q.child(emission);
    var result = try c.shot(p, e, depth + 1);
    if (e == null or !e.?.is("ArcEmissionModel")) try out.put(c.a, &result, "emission", "SingleEmissionModel");
    return result;
}

pub fn sky(c: *const Compiler, q: Record, depth: u8) !Node {
    const a = c.a;
    if (q.is("WindlashModel")) return out.node(a, .{ .kind = "wind", .duration = try q.frames("windlashDuration"), .low = q.value("distanceMin"), .high = q.value("distanceMax"), .interval = try q.frames("windInterval"), .speed = q.value("speedMultiplier"), .moab = q.value("affectMoab"), .arrow = try child(c, q, "windProjectile", "emission", depth), .vacuum = try child(c, q, "vacuumProjectile", "vacuumEmission", depth) });
    if (q.is("ChilledModel")) return out.node(a, .{ .kind = "chill", .duration = try q.frames("chilledDuration"), .slow = try q.frames("slowDuration"), .multiplier = q.value("multiplier"), .radius_multiplier = q.value("radiusMultiplier"), .radius = q.value("slowRadius"), .moab = q.value("affectMoab"), .first = q.value("moabStageOneSlowMod"), .second = q.value("moabStageTwoSlowMod"), .reach = q.value("shrapnelRange"), .count = q.value("shrapnelCount"), .cost = q.value("pierceCost"), .shard = try child(c, q, "projectile", "emission", depth) });
    if (q.is("GalvanizedModel")) return out.node(a, .{ .kind = "charge", .duration = try q.frames("duration"), .radius = q.value("radius"), .turn = q.value("turnStrength"), .angle = q.value("maxAngle"), .cooldown = try q.frames("emitCooldown"), .stun = try q.frames("stunDuration"), .damage = @as(i32, @intFromFloat(try q.number("stunDamage"))), .bolt = try child(c, q, "projectile", "emission", depth), .magnet = try q.values("magnetBloonProperties"), .types = try q.values("chainLightningDamageTypes") });
    if (q.is("LightningRodEmitModel")) {
        const rod = try q.require("projectile");
        const age = try rod.behavior("AgeModel") orelse return error.MissingRod;
        const b = try rod.behavior("LightningRodModel") orelse return error.MissingRod;
        return out.node(a, .{ .kind = "rod", .projectileName = rod.name(), .pierce = rod.value("pierce"), .cooldown = try q.frames("cooldown"), .spacing = q.value("minEmitDistance"), .radius = b.value("radius"), .base = b.value("towerBaseRadius"), .scale = b.value("scaleWithTowerRadius"), .interval = try b.frames("zapCooldown"), .lifespan = try age.frames("lifespan"), .bolt = try child(c, b, "projectile", "emission", depth) });
    }
    if (q.is("BloonTagDamageOverrideModel")) return out.node(a, .{ .kind = "override", .tags = try q.values("bloonIds"), .extra = q.value("damageAdditive") });
    if (q.is("EmitOnDamageWithStateModel")) return out.node(a, .{ .kind = "remains", .tags = try q.values("bloonIds"), .states = try q.values("bloonStates"), .popped = q.value("mustBePopped"), .patch = try child(c, q, "projectile", "emission", depth) });
    if (q.is("FrozenRemainsExplosionModel")) return out.node(a, .{ .kind = "explode", .fraction = q.value("fraction"), .explosion = try child(c, q, "projectile", "emission", depth) });
    return .{};
}
pub fn shark(c: *const Compiler, q: Record, depth: u8) !Node {
    const follower = try q.require("bloonFollowProjectileModel");
    const p = try q.require("thrashingProjectileModel");
    const latch = try follower.behavior("LatchToBloonModel") orelse return .{};
    const repeat = try follower.behavior("CreateProjectileOnIntervalModel") orelse return .{};
    if (!std.mem.eql(u8, (try repeat.require("projectile")).name(), p.name())) return .{};
    const age = try follower.behavior("AgeModel") orelse return error.MissingAge;
    const limit = q.value("maxGrabBloonName");
    const promoted = if (limit.is("Ceramic")) "Moab" else if (limit.is("Bfb")) "Zomg" else try limit.text();
    var thrash = try c.projectile(p, depth + 1);
    try out.put(c.a, &thrash, "emission", "SingleEmissionModel");
    return out.node(c.a, .{ .layer = (try c.layers.get(try limit.text())).value("layerNumber"), .promoted = (try c.layers.get(promoted)).value("layerNumber"), .max_rbe = q.value("maxPullRbe"), .scale = q.value("bloonPopTimeScale"), .post = try q.frames("postDragTime"), .interval = try q.frames("thrashingProjectileRate"), .max_time = q.value(if (q.truth("maxMoabGrabTime")) "maxMoabGrabTime" else "maxMoabGrabTimeMegalodon"), .dps = q.value("moabDamagePerSecond"), .percent = q.value("maxMoabDamagePercentPerSecond"), .speed = latch.value("bloonSpeedMultiplier"), .detach = latch.value("postBloonDestroyTimeFrames"), .latch_age = try age.frames("lifespan"), .rate = repeat.value("intervalFrames"), .thrash = thrash });
}
