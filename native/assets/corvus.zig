//! Project the spellbook, SpiritTower and Corvus manager inputs. The
//! spell's attack also appears on the caster or spirit. Register it once.
const std = @import("std");
const graph = @import("graph.zig");
const out = @import("output.zig");
const Record = graph.Record;
const Node = out.Node;
const Compiler = @import("compiler.zig").Compiler;
const Text = out.Text;

fn projectile(c: *const Compiler, p: Record, emission: ?Record) !Node {
    errdefer std.log.err("Corvus projectile {s} [{d}]", .{ p.name(), p.id });
    var raw = try c.shot(p, emission, 0);
    // The spirit controller supplies the transform, pause and lifecycle
    // of these shots. The combat pipeline retains the collision rules.
    var remaining = raw.get("behaviors");
    for ([_]Text{
        "CorvusSpellProjectileModel",                  "SyncProjectileMovementToTowerModel",
        "AnimateParentTowerOnCollideModel",            "DestroyProjectileIfModelChangedModel",
        "FilterProjectileCollisionIfTowerPausedModel", "SyncCamoDetectionWithTowerModel",
    }) |key| remaining = try out.without(c.a, remaining, key);
    try out.put(c.a, &raw, "behaviors", remaining);
    return @import("projectile.zig").resolve(c.a, raw, 0);
}

fn spell(c: *const Compiler, s: Record) !Node {
    const a = c.a;
    var row = try out.node(a, .{
        .name = s.value("locsId"),
        .index = s.value("spellType"),
        .level = s.value("unlocksAtLevel"),
        .cost = s.value("initialManaCost"),
    });
    if (s.has("duration")) try out.put(a, &row, "duration", try s.frames("duration"));
    if (s.has("cooldown")) try out.put(a, &row, "cooldown", try s.frames("cooldown"));
    if (s.has("ongoingManaCost")) try out.extend(a, &row, .{
        .drain = s.value("ongoingManaCost"),
        .interval = try s.frames("manaDrainInterval"),
    });
    for ([_]Text{
        "orbitSpeedMultiplier", "turnSpeedMultiplier", "sizeMultiplier",    "rehitCooldownMultiplier",
        "manaPerLifeAbsorbed",  "maxLivesAbsorbed",    "spellRecoveryRate", "cashPerMana",
        "speedBonusFrames",
    }) |key| if (s.has(key)) try out.put(a, &row, key, s.value(key));
    if (s.has("absorptionDuration")) try out.put(a, &row, "absorb", try s.frames("absorptionDuration"));
    if (s.has("attack")) {
        const attack = try s.require("attack");
        const w = try attack.only("weapons") orelse return error.InvalidSpell;
        try out.extend(a, &row, .{
            .period = try w.frames("rate"),
            .range = attack.value("range"),
            .shot = try projectile(c, try w.require("projectile"), try w.child("emission")),
        });
        if (try w.behavior("SpinModel")) |spin| try out.put(a, &row, "turn", try spin.number("rotationPerSecond") / 60);
    } else if (s.has("projectile") or s.has("projectileModel")) {
        const p = try s.require(if (s.has("projectile")) "projectile" else "projectileModel");
        try out.put(a, &row, "shot", try projectile(c, p, null));
    }
    return row;
}

pub fn book(c: *const Compiler, t: Record, sub: Record) !Node {
    const a = c.a;
    const spirit = try sub.require("towerModel");
    const move = try spirit.behavior("SpiritTowerMovementModel") orelse return error.MissingSpirit;
    var motion = try out.fields(a, move, &.{
        "distance", "tolerance",         "accelerationPerFrame",                "speed", "minSpeedPerFrame", "maxSpeedPerFrame",
        "rotation", "accelerateInAngle", "startDeceleratingIfAngleGreaterThan",
    });
    for ([_]Text{ "searchDelay", "delayUntilNoTargetRetreat", "delayBetweenIdleMin", "delayBetweenIdleMax" }) |key|
        try out.put(a, &motion, key, try move.frames(key));
    const passive = try t.behavior("SpiritualWillModel") orelse return error.MissingSpirit;
    var result = try out.node(a, .{ .motion = motion, .regen = passive.value("manaPerSecond") });
    var attacks = try spirit.list();
    while (try attacks.next()) |entry| {
        if (!@import("source.zig").eq(entry.name(), "AttackModel_Attack_SpiritAttack")) continue;
        const w = try entry.only("weapons") orelse return error.MissingSpirit;
        try out.put(a, &result, "main", try projectile(c, try w.require("projectile"), try w.child("emission")));
    }
    if (!result.has("main")) return error.MissingSpirit;
    var it = try t.list();
    while (try it.next()) |q| {
        if (q.has("locsId") and q.has("spellType")) {
            try out.append(a, &result, "spells", try spell(c, q));
        } else if (q.is("AttunementModel")) {
            try out.put(a, &result, "attune", .{ q.value("maxSpeedMultiplier"), q.value("maxDamageMultiplier") });
        } else if (q.is("BalanceModel")) {
            try out.put(a, &result, "balance", .{
                q.value("maxGenerationManaPoolThreshold"), q.value("minGenerationManaPoolThreshold"),
                q.value("maxGenerationRate"),              q.value("minGenerationRate"),
            });
        }
    }
    return result;
}
