//! Ability activation gates and linked actions. Keep unsupported classes
//! visible in the catalog so the resolver can distinguish incomplete effects.
const std = @import("std");
const src = @import("source.zig");
const out = @import("output.zig");
const graph = @import("graph.zig");
const active = @import("active.zig");
const resolve = @import("resolve.zig");
const Compiler = @import("compiler.zig").Compiler;
const Record = graph.Record;
const Text = out.Text;
const Node = out.Node;
const Allocator = std.mem.Allocator;

fn shells(a: Allocator, model: Record, trigger: Record) !Node {
    const change = try model.behavior("ChangeDamageTypeModel") orelse return error.MissingShellDamage;
    var mods = out.array(a);
    var damage: f32 = 0;
    var it = try model.list();
    while (try it.next()) |b| {
        if (!b.is("MutateProjectileOnAbilityModel")) continue;
        damage += try b.number("damageIncrease");
        try out.add(a, &mods, try @import("filters.zig").modifier(a, try b.require("projectileBehaviorModel")));
    }
    return out.node(a, .{
        .kind = "shells",
        .duration = change.value("lifespanFrames"),
        .count = trigger.value("countIncrease"),
        .immune = change.value("immuneBloonProperties"),
        .damage = out.integral(damage),
        .modifiers = mods,
    });
}

fn presentation(b: Record) bool {
    // AbilityTriggerEclipse.Process (11242a0) animates a render feature.
    if (b.is("CreateTowersInSequenceAbilityIconModel")) return true;
    if (b.is("AbilityTriggerEclipseModel") or b.is("ToggleEffectWhileAbilityActiveModel")) return true;
    for ([_]Text{ "CreateEffect", "CreateSound", "CreateRandomSound", "SwitchDisplay", "ZeroRotationOnAbility", "Display", "PlayAnimation" }) |prefix| {
        if (src.has(b.kind(), prefix)) return true;
    }
    return false;
}

pub fn describe(c: *const Compiler, t: Record, m: Record) !Node {
    const a = c.a;
    var effects = out.array(a);
    var missing = out.array(a);
    var linked = out.array(a);
    var shared = out.array(a);
    var toggle: ?bool = null;
    var blocked = Node{};
    var overfill = Node{};
    const base = t.value("baseId");
    const search = try m.behavior("FindDeploymentLocationModel");
    const barrier = if (base.is("DanDMonke")) try @import("ability_effects.zig").barrier(c, m) else Node{};
    if (barrier.exists()) try out.add(a, &effects, barrier);
    const frostbite = if (base.is("Silas")) try @import("frost.zig").frostbite(c, m) else Node{};
    if (frostbite.exists()) try out.add(a, &effects, frostbite);
    const shell = if (base.is("CaptainChurchill")) try m.behavior("MutateCreateProjectileOnExhaustPierceOnAbilityModel") else null;
    if (shell) |v| try out.add(a, &effects, try shells(a, m, v));
    var it = try m.list();
    while (try it.next()) |b| {
        if (barrier.exists() and b.any(&.{ "MagicBarrierDisplayModel", "CreateProjectileOnAbilityActivateModel", "LeakDamageMultiplierModel", "AbilityCancelLeakModel" })) continue;
        if (frostbite.exists() and b.any(&.{ "ChangeDamageTypeModel", "MutateProjectileOnAbilityModel" })) continue;
        if (shell != null and b.any(&.{ "ChangeDamageTypeModel", "MutateProjectileOnAbilityModel", "ChangeProjectileDisplayModel", "MutateCreateProjectileOnExhaustPierceOnAbilityModel" })) continue;
        if (search) |q| {
            if (q.id == b.id) continue;
            if (b.is("ActivateAttackModel")) {
                const unit = try active.deploy(c, q, b);
                if (unit.exists()) {
                    try out.add(a, &effects, unit);
                    continue;
                }
                try out.add(a, &missing, q.kind());
            }
        }
        if (b.is("TargetSelectedPointModel") and try m.behavior("ComortaratedStrikeModel") != null) continue;
        if (b.is("BlockAbilityDuringAbilityModel")) {
            blocked = try out.node(a, try b.values("abilityNames"));
        } else if (b.is("ToggleableAbilityBehaviorModel") and b.truth("syncAbilityCooldowns")) {
            toggle = try b.flag("startsToggledOn");
        } else if (b.is("ActivateAbilitiesOnAbilityModel") and (base.is("SniperMonkey") or base.is("HeliPilot"))) {
            try out.add(a, &linked, b.value("abilityToFind"));
        } else if (b.is("AbilityShareCooldownWithAbilityModel")) {
            var ids = std.mem.splitScalar(u8, try b.text("abilityIds"), ',');
            while (ids.next()) |id| try out.add(a, &shared, id);
        } else if (b.is("BloonscrapperAbilityBehaviorModel")) {
            overfill = try out.node(a, .{ b.value("percentThreshold"), b.value("percentCooldownPerThreshold") });
        } else if (b.is("EruptionModel")) {
            const attack = try m.behavior("ActivateAttackModel") orelse return error.MissingEruption;
            try out.add(a, &effects, .{ .kind = "eruption", .duration = try active.frames(attack, "lifespan"), .life = b.value("projectileLifespanMult") });
        } else if (b.is("OverchargeModel")) {
            try out.add(a, &effects, .{
                .kind = "overcharge",
                .max = b.value("maxStacks"),
                .step = try b.frames("durationPerStack"),
                .decay = b.value("stacksLostPerDuration"),
                .multiplier = b.value("rateModifierPerStack"),
            });
        } else if (b.is("ScrapToCashModel")) {
            try out.add(a, &effects, .{ .kind = "scrapCash" });
        } else if (!presentation(b)) {
            const effect = @import("ability_effects.zig").describe(c, t, b) catch |err| {
                if (!resolve.unsupported(err)) return err;
                try out.add(a, &missing, try @import("std").fmt.allocPrint(a, "{s}/{s}", .{ b.kind(), @errorName(err) }));
                continue;
            };
            if (effect.exists()) try out.add(a, &effects, effect) else try out.add(a, &missing, b.kind());
        }
    }
    var interval: i32 = 0;
    var list = try t.list();
    while (try list.next()) |b| {
        if (b.is("ActivateAbilityAfterIntervalModel") and src.eq((try b.require("abilityModel")).name(), m.name())) {
            interval = try active.frames(b, "interval");
            break;
        }
    }
    var passive = out.array(a);
    inline for (.{ "PreLeak", "Leak", "LivesLost", "RoundEnd" }) |key| {
        if (m.truth("activateOn" ++ key)) try out.add(a, &passive, key);
    }
    var result = try out.node(a, .{
        // Knowledge can add multiple abilities with empty model names.
        .key = if (m.truth("modelName")) try m.text("modelName") else if (m.name().len > 0) m.name() else try m.text("displayName"),
        .name = m.value("displayName"),
        .cooldown = m.value("cooldown"),
        .between = m.value("canActivateBetweenRounds"),
        .cost = m.value("livesCost"),
        .enabled = m.value("enabled"),
        .addedViaUpgrade = m.value("addedViaUpgrade"),
        .passive = passive,
        .shared = m.value("sharedCooldown"),
        .roundLimit = m.value("maxActivationsPerRound"),
        .gameLimit = m.value("maxActivationsPerGame"),
        .extra = m.value("additionalCharges"),
        .startReady = m.value("startOffCooldown"),
        .scale = m.value("cooldownSpeedScale"),
        .reset = m.value("resetCooldownOnTierUpgrade"),
        .restricted = m.value("restrictAbilityAfterMaxRoundTimer"),
        .hidden = m.value("isHidden"),
        .sharedWith = shared,
        .linked = linked,
        .toggle = toggle,
        .interval = interval,
        .overfill = overfill,
        .effects = effects,
        .missing = missing,
    });
    if (blocked.nonempty()) try out.put(a, &result, "blocked", blocked);
    return result;
}
