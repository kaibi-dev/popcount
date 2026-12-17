//! Projectile effects attached to a bloon. Retain layer, duration, refresh
//! and trigger conditions separately so split children inherit the right state.
const std = @import("std");
const graph = @import("graph.zig");
const out = @import("output.zig");
const filter = @import("filters.zig");
const kinds = @import("behaviors.zig");
const Compiler = @import("compiler.zig").Compiler;
const Record = graph.Record;
const Text = out.Text;
const Node = out.Node;
const Allocator = std.mem.Allocator;
const max_tick = std.math.maxInt(i32);

fn adjustments(a: Allocator, p: Record, q: Record) !Node {
    var result = out.array(a);
    const key = try q.value("mutationId").text();
    var it = try p.list();
    while (try it.next()) |m| {
        if (m.is("SlowModifierForTagModel") and q.any(&.{ "SlowModel", "SlowMinusAbilityDurationModel" }) and std.mem.indexOf(u8, key, try m.text("slowId")) != null) {
            try out.add(a, &result, .{ .tags = .{m.value("tag")}, .speed = m.value("slowMultiplier"), .reset = m.value("resetToUnmodified"), .prevent = m.value("preventMutation"), .invert = m.value("makeNotTag"), .override = @max(0, try m.frames("lifespanOverride")) });
        } else if (m.is("FreezeModifierForTagsModel") and q.is("FreezeModel") and std.mem.indexOf(u8, key, try m.text("freezeId")) != null) {
            const tags = try m.values("tags");
            if (tags.len > 0) try out.add(a, &result, .{ .tags = tags, .duration = m.value("freezeTimeMultiplier"), .reset = m.value("resetToUnmodified"), .prevent = m.value("preventMutation") });
        } else if (m.is("AddBehaviorModifierForTagModel") and q.is("AddBehaviorToBloonModel") and m.value("mutatorId").is(key)) {
            try out.add(a, &result, .{ .tags = .{m.value("tag")}, .duration = m.value("mutatorMultiplier") });
        }
    }
    return result;
}

fn periodic(a: Allocator, q: Record) !Node {
    const d = try q.only("behaviors") orelse return .{};
    if (d.is("DamageOverTimeForTagModel") and d.value("tag").is("Moabs")) {
        const gate = try q.child("filter") orelse return .{};
        if (!gate.is("FilterMoabModel") or try gate.flag("flip")) return .{};
    } else if (!d.is("DamageOverTimeModel")) return .{};
    if (d.truth("damageOnDestroy") or d.truth("payloadCount")) return .{};
    var mods = out.array(a);
    var it = try d.children("damageModifierModels");
    while (try it.next()) |m| {
        if (!m.is("DamageModifierForTagModel")) return .{};
        try out.add(a, &mods, try filter.modifier(a, m));
    }
    return out.node(a, .{ .damage = out.integral(try d.number("damage")), .immune = d.value("immuneBloonProperties"), .interval = try d.frames("interval"), .delay = try d.frames("initialDelay"), .immediate = d.value("triggerImmediate"), .distribute = d.value("distributeToChildren"), .overrideDistribution = d.truth("overrideDistributionBlocker"), .modifiers = mods });
}

fn unstableDamage(a: Allocator, b: Record) !Node {
    var result = out.object();
    const normal = out.integral(try b.number("defaultBloonDmg"));
    const moab = out.integral(try b.number("defaultMoabDmg"));
    try out.put(a, &result, "", .{ normal, moab });
    for ([_]Text{ "baseIdToBloonDmg", "baseIdToMoabDmg" }, 0..) |field, i| {
        for (try b.values(field)) |v| {
            const k, const dmg = try v.pair();
            const name = try k.text();
            if (!result.has(name)) try out.put(a, &result, name, .{ normal, moab });
            (try out.rows(&result, name))[i] = out.integral(try dmg.number());
        }
    }
    return result;
}

fn attached(c: *const Compiler, q: Record, depth: u8) !Node {
    if (depth >= 4) return .{};
    const a = c.a;
    const b = try q.only("behaviors") orelse return .{};
    if (!b.any(&.{ "EmitOnPopModel", "EmitOnDestroyModel", "UnstableConcoctionSplashModel", "ProjectileOverTimeModel", "CarryProjectileModel" })) return .{};
    const timer = b.is("ProjectileOverTimeModel");
    const emission = try b.child(if (timer) "emissionModel" else "emission") orelse return .{};
    const child = try b.child(if (timer) "projectileModel" else "projectile") orelse return .{};
    var shot = try c.shot(child, emission, depth + 1);
    var unstable = Node{};
    if (b.is("UnstableConcoctionSplashModel")) {
        const k = "DamageModifierUnstableConcoctionModel";
        if (!try shot.get("behaviors").hasString(k)) return .{};
        try out.extend(a, &shot, .{ .behaviors = try out.without(a, shot.get("behaviors"), k), .damage = out.integral(try b.number("defaultBloonDmg")) });
        unstable = try unstableDamage(a, b);
    }
    if (b.is("CarryProjectileModel") and !out.truth(shot.get("projectileSpeed")) and !shot.get("ageFrames").exists()) try out.put(a, &shot, "ageFrames", max_tick);
    if (b.has("pierceOverride") and try b.number("pierceOverride") > 0) try out.put(a, &shot, "pierce", out.integral(try b.number("pierceOverride")));
    return out.node(a, .{ .event = b.kind(), .ignore = b.truth("ignoreSameFrameDegrade"), .unstable = unstable, .interval = if (timer) try b.frames("interval") else 0, .delay = if (timer) try b.frames("initialDelay") else 0, .immediate = timer and b.truth("triggerImmediate"), .selfHit = timer and b.truth("collideWithSelf"), .emitOnDestroy = timer and b.truth("emitOnDestroy"), .shot = shot });
}

fn group(a: Allocator, r: Record, key: Text, fallback: Text) !Node {
    const values = try r.values(key);
    if (values.len > 0) return out.node(a, values);
    return out.node(a, .{r.value(fallback)});
}
fn present(items: Node) !bool {
    for (try items.list()) |v| if (out.truth(v)) return true;
    return false;
}

pub fn describe(c: *const Compiler, p: Record, q: Record, depth: u8) !Node {
    const a = c.a;
    const kind = q.kind();
    if (!kinds.member(&kinds.mutation, kind)) return .{};
    const id = q.value("mutationId");
    if (q.is("KnockbackModel") or q.is("BloonSlapModel")) {
        const slap = q.is("BloonSlapModel");
        return out.node(a, .{ .kind = kind, .id = id, .frames = try q.frames("lifespan"), .layers = if (slap) @as(i32, 1) else 9999999, .knockback = .{ q.value("lightMultiplier"), q.value("heavyMultiplier"), q.value(if (slap) "heavyMultiplier" else "moabMultiplier") } });
    }
    if (q.is("SlowMaimMoabModel")) {
        var times = out.object();
        var duration: i32 = 0;
        for ([_]Text{ "Moab", "Bfb", "Ddt", "Zomg", "Bad" }, [_]Text{ "moabDuration", "bfbDuration", "ddtDuration", "zomgDuration", "badDuration" }) |name, field| {
            const t = try q.frames(field);
            try out.put(a, &times, name, t);
            duration = @max(duration, t);
        }
        return out.node(a, .{ .kind = kind, .id = "SlowMaimMoab", .frames = duration, .layers = 1, .maim = times, .speed = q.value("multiplier"), .moabs = q.value("overrideBadSlowImmunity"), .after = true, .bonus = out.integral(try q.number("bloonPerHitDamageAddition")) });
    }
    var layers = try q.int("layers");
    const frames = try q.frames("lifespan");
    if (q.is("AddBehaviorToSingleBloonModel")) {
        const effect = try q.only("behaviors") orelse return .{};
        if (!q.truth("firstHitOnly") or !effect.is("IncreaseDamageFromAllTypesModel")) return .{};
        return out.node(a, .{
            .kind = kind,
            .id = id,
            .frames = frames,
            .layers = layers,
            .bonus = out.integral(try effect.number("amount")),
            .after = true,
            .onlyDamage = q.truth("applyOnlyIfDamaged"),
            .dontCopy = q.truth("dontCopy"),
        });
    }
    if (q.is("AddBonusDamagePerHitToBloonModel")) {
        var states = out.array(a);
        if (try q.child("filter")) |rule| {
            if (rule.is("FilterWithTagsModel")) return out.node(a, .{
                .kind = kind,
                .id = id,
                .frames = frames,
                .layers = layers,
                .bonus = out.integral(try q.number("perHitDamageAddition")),
                .filters = try filter.describe(a, q, .{ .extra = rule }),
                .after = true,
                .retain = q.truth("dontRemoveOnBloonDegrade"),
            });
            if (!rule.is("FilterMutatedTargetModel")) return .{};
            try out.add(a, &states, .{ .ids = try group(a, rule, "mutationIds", "mutationId"), .inverse = rule.value("inverse") });
        }
        return out.node(a, .{ .kind = kind, .id = id, .frames = frames, .layers = layers, .bonus = out.integral(try q.number("perHitDamageAddition")), .filters = .{ .states = states }, .after = true, .retain = q.truth("dontRemoveOnBloonDegrade") });
    }
    if (q.is("RemoveDamageTypeModifierModel") or q.is("RemoveBloonTypeModifierModel")) {
        return out.node(a, .{ .kind = kind, .id = id, .frames = frames, .layers = layers, .strip = if (q.truth("removeAll")) @as(i32, 65535) else try q.int("bloonPropertiesToRemove"), .after = true });
    }
    const after = try q.int("collisionPass") > 0;
    if (q.is("AddTagToBloonModel")) return out.node(a, .{ .kind = kind, .id = id, .frames = frames, .layers = layers, .tag = q.value("bloonTag"), .after = after });
    if (!id.truth() and !q.is("FreezeModel") or layers < 0 or q.truth("enablePercentChanceToFreeze")) return .{};
    const gated = q.truth("filter") or q.truth("filters");
    if (q.truth("checkFilterBeforeApplying") and gated) return .{};
    var filters = out.object();
    var dot = Node{};
    var payload = Node{};
    var reward = Node{};
    var mark = out.integral(0);
    var visual = false;
    if (q.is("SlowForBloonModel")) {
        const tags = try group(a, q, "bloonTags", "bloonTag");
        const ids = try group(a, q, "bloonIds", "bloonId");
        const excluding = try q.flag("excluding");
        if (try present(ids)) {
            try out.put(a, &filters, if (excluding) "excludeBase" else "requireBase", ids);
        } else if (try present(tags)) {
            if (excluding) try out.put(a, &filters, "exclude", tags) else try out.put(a, &filters, "require", .{tags});
        } else return .{};
    }
    if (q.is("AddBehaviorToBloonModel")) {
        if (try q.int("stackCount") > 1) return .{};
        if (gated) {
            filters = try filter.describe(a, q, .{ .extra = try q.child("filter") });
            if (!filters.exists()) return .{};
        }
        dot = try periodic(a, q);
        payload = try attached(c, q, depth);
        if (try q.only("behaviors")) |b| {
            if (b.is("HauntModel")) return out.node(a, .{
                .kind = kind,
                .id = id,
                .frames = frames,
                .layers = layers,
                .filters = filters,
                .after = after,
                .haunt = .{
                    .mana = b.value("manaPerRbe"),
                    .bonus = b.value("bonusEnergyDamage"),
                    .shot = try c.shot(try b.require("projectileOnDestroyModel"), try b.child("singleEmissionModel"), depth + 1),
                },
            });
            if (b.is("IncreaseDamageFromTypeModel")) {
                for (try b.values("damageTypes")) |name| if (!name.is("Cold") and !name.is("Frigid") and !name.is("Glacier")) return .{};
                return out.node(a, .{ .kind = kind, .id = id, .frames = frames, .layers = layers, .filters = filters, .after = after, .coldBonus = out.integral(try b.number("amount")) });
            }
            if (b.is("ReduceLeakDamageModel")) return out.node(a, .{
                .kind = kind,
                .id = id,
                .frames = if (frames <= 0) max_tick else frames,
                .layers = layers,
                .filters = filters,
                .after = after,
                .leakMultiplier = b.value("multiplier"),
            });
            if (b.is("GrowBlockModel") or b.is("IgnoreDmgImmunityModel") or b.is("HexModel")) {
                if (frames <= 0 or (b.is("IgnoreDmgImmunityModel") and try b.number("chance") < 1)) return .{};
                var effect = try out.node(a, .{
                    .kind = kind,
                    .id = id,
                    .frames = frames,
                    .layers = layers,
                    .filters = filters,
                    .after = after,
                });
                if (b.is("GrowBlockModel")) try out.put(a, &effect, "blockGrowth", true);
                if (b.is("IgnoreDmgImmunityModel")) try out.put(a, &effect, "onCollision", b.value("removeBloonProperties"));
                if (b.is("HexModel")) {
                    try out.put(a, &effect, "hex", b.value("damagePercentOfMax"));
                    try out.put(a, &effect, "dot", .{
                        .damage = 0,
                        .immune = 0,
                        .interval = try b.frames("interval"),
                        .distribute = false,
                    });
                }
                return effect;
            }
            visual = b.is("CreateEffectOnPopModel");
            if (b.is("GiveCashOnPopModel")) reward = try out.node(a, .{ b.value("flatCashAmount"), b.value("cashMultiplier") });
            if (b.is("DesperadoMarkModel")) mark = try out.node(a, b.value("desperadoDamageMultiplier"));
        } else visual = q.truth("overlayType") and try (try q.list()).count() == 0;
        if (!dot.exists() and !payload.exists() and !visual and !reward.exists() and !out.truth(mark)) return .{};
    }
    // Freeze.Collide (fe4020) checks these two tags independently of
    // canFreezeMoabs and the layer's general slow immunity.
    if (q.is("FreezeModel") and q.truth("bossImmunity")) {
        try out.append(a, &filters, "exclude", "Bad");
        try out.append(a, &filters, "exclude", "Boss");
    }
    const timed = try q.number("lifespan") > 0;
    if (!timed and !reward.exists() and !payload.get("unstable").nonempty()) return .{};
    const damage = try p.behavior("DamageModel");
    if (q.truth("matchLayersWithDamage")) if (damage) |d| {
        layers += @intFromFloat(try d.number("damage"));
    };
    const chance = if (q.is("SlowForBloonModel") or !q.has("chance")) out.integral(0) else if (try q.number("chance") >= 1) out.integral(1) else try out.node(a, q.value("chance"));
    return out.node(a, .{ .kind = kind, .id = if (id.truth()) id else graph.Value{ .string = "Freeze" }, .layers = layers, .frames = if (timed) frames else max_tick, .chance = chance, .cashOnPop = reward, .mark = mark, .unique = q.truth("isUnique"), .cascadeMutators = q.truth("cascadeMutators"), .noRefresh = q.truth("dontRefreshDuration"), .retain = q.truth("dontRemoveOnBloonDegrade") or id.is("Stun:BigSqueeze"), .moabs = q.truth("canFreezeMoabs"), .attached = payload, .visual = visual, .filters = filters, .onlyDamage = q.truth("applyOnlyIfDamaged") and damage != null, .dontCopy = q.truth("dontCopy"), .glue = q.fallback("glueLevel", .{ .int = 0 }), .after = after, .dot = dot, .speed = q.fallback("speed", q.fallback("multiplier", .{ .int = 1 })), .blockGrowth = q.truth("growBlockModel"), .adjustments = try adjustments(a, p, q) });
}
