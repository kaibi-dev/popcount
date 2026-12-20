//! Apply TModel modifiers to the decoded graph before compiling timings,
//! child attacks and shop data. Modifier order follows TowerModel.mods.
const std = @import("std");
const graph = @import("graph.zig");
const patch = @import("patch.zig");
const src = @import("source.zig");
const Text = src.Text;
const Allocator = std.mem.Allocator;
const Record = graph.Record;
const Editor = patch.Editor;
const csv = @import("scene.zig").csv;

pub const Kind = enum {
    TinyTornadoesModModel,
    AlternateArcModModel,
    PlacementAreaTypeRangeBuffModModel,
    AddAbilityToTowerModModel,
    TCBOOModModel,
    CeramicShockModModel,
    TargetedPineapplesModModel,
    GorgonStormModModel,
    PaintStripperModModel,
    ColdFrontModModel,
    HealthyBananasModModel,
    WeaponReloadPercentageModModel,
    ProjectileRangePercentageModModel,
    ProjectilePierceModModel,
    DamageTypeModModel,
    EmissionArcCountModModel,
    RangeModModel,
    ProjectileRadiusModModel,
    RetargetIncreaseModModel,
    DamageModifierForTagModModel,
    RecurringRangsModModel,
    SlowModifierModModel,
    SlowModifierForTagModModel,
    PushBackIncreaseModModel,
    FreezeModifierModModel,
    TurboDurationIncreaseModModel,
    CreateEffectOnAbilityModModel,
    ProjectileSpeedModModel,
    ProjectileTrackTargetModModel,
    DamageOverTimeModModel,
    DamageModifierForBloonTypeModModel,
    AbilityCooldownTimeModModel,
    WeaponReloadReductionModModel,
    CashPerRoundModModel,
    LivesModModel,
    CashModModel,
    AbilityCooldownPercentageModModel,
    SupportMaxRangeModModel,
    KnockbackModModel,
    WindModModel,
    IgnoreImmunityForBloonTypeModModel,
    ActivateAttackModModel,
    IncreaseRangeModModel,
    IgnoreBlockersModModel,
    AcidPoolModModel,
    DiscountZoneModModel,
    BankModModel,
    TowerExpireModModel,
    ImfLoanModModel,
    CashIncreaseModModel,
    CallToArmsModModel,
    EatBloonModModel,
};
pub const Binding = struct { name: Text, mod: Record, kind: Kind };

pub fn apply(a: Allocator, g: *const graph.Graph, bindings: []const Binding, beams: ?Record) !*const graph.Graph {
    if (bindings.len == 0 and beams == null) return g;
    var editor = try Editor.init(a, g);
    try editor.isolateTowers();
    var towers = try editor.view.root().children("towers");
    while (try towers.next()) |tower| {
        if (beams) |q| try @import("knowledge_shots.zig").beams(&editor, tower, q);
        var it = try tower.children("mods");
        var scope: ?[]const patch.Link = null;
        while (try it.next()) |edge| {
            var targets: ?[]const Text = null;
            for (bindings) |b| {
                if (!edge.value("mod").is(b.name)) continue;
                errdefer std.log.err("{s} on {s} via {s}", .{ b.name, tower.name(), @tagName(b.kind) });
                if (scope == null) scope = try editor.descendants(tower);
                if (targets == null) targets = try csv(a, try edge.text("target"));
                try change(&editor, tower, scope.?, b, targets.?);
                // AbilityCooldownPercentageModModel.Mutate (15eb980)
                // visits abilities attached by earlier knowledge nodes.
                if (b.kind == .AddAbilityToTowerModModel) {
                    @memset(editor.visited, 0);
                    scope = null;
                }
            }
        }
    }
    return editor.view;
}

// MutatorModModel.HasTargetName (13c4ac0) allows the full suffix, then
// retries after dropping exactly one trailing underscore.
fn matches(targets: []const Text, q: Record) bool {
    if (targets.len == 0) return true;
    const name = q.name();
    const fixed = if (std.mem.endsWith(u8, name, "_")) name[0 .. name.len - 1] else name;
    for (targets) |s| {
        if (std.mem.endsWith(u8, name, s) or std.mem.endsWith(u8, fixed, s)) return true;
    }
    return false;
}

fn weaponName(targets: []const Text, q: Record) bool {
    if (targets.len == 0) return true;
    outer: for (targets) |target| {
        var i: usize = 0;
        for (q.name()) |c| {
            if (c == ' ') continue;
            if (i == target.len or c != target[i]) continue :outer;
            i += 1;
        }
        if (i == target.len) return true;
    }
    return false;
}

fn damageTag(e: *Editor, q: Record, m: Record) !void {
    const tag = try m.text("bloonTag");
    if (try q.behavior("DamageModifierForTagModel")) |rule| {
        if (rule.value("tag").is(tag)) {
            try e.add(rule, "damageMultiplier", try m.number("multiplierAdditive"));
            try e.add(rule, "damageAddative", try m.number("addative"));
            return;
        }
    }
    const rule = try e.template("DamageModifierForTagModel");
    try e.set(rule, "_name", q.value("_name"));
    try e.set(rule, "tag", m.value("bloonTag"));
    try e.set(rule, "tags", try e.array(&.{m.value("bloonTag")}, false));
    try e.number(rule, "damageMultiplier", 1 + try m.number("multiplierAdditive"));
    try e.number(rule, "damageAddative", try m.number("addative"));
    for ([_]Text{ "mustIncludeAllTags", "applyOverMaxDamage", "ignoreTag" }) |key| try e.set(rule, key, .{ .boolean = false });
    try e.append(q, "behaviors", rule);
    try e.set(q, "hasDamageModifiers", .{ .boolean = true });
}

fn tierMatches(t: Record, m: Record) !bool {
    const tiers = try t.values("tiers");
    if (tiers.len < 3) return false;
    inline for (.{ "path1Tier", "path2Tier", "path3Tier" }, 0..) |prefix, j| {
        const tier = try tiers[j].integer();
        if (tier < try m.int(prefix ++ "Min") or tier > try m.int(prefix ++ "Max")) return false;
    }
    return true;
}

fn isAttack(q: Record) bool {
    return q.has("weapons") and q.has("fixedRange") and q.has("attackThroughWalls");
}
// Generic GetDescendants<T> includes subclasses. Leave Record.is exact
// for projection paths that dispatch subclasses to different handlers.
fn straight(q: Record) bool {
    return q.any(&.{ "TravelStraitModel", "TravelCurvyModel", "TravelStraitSlowdownModel" });
}
fn arc(q: Record) bool {
    return q.any(&.{ "ArcEmissionModel", "RandomArcEmissionModel" });
}
fn dot(q: Record) bool {
    return q.is("DamageOverTimeModel") or q.is("DamageOverTimeForTagModel") or q.is("DamageOverTimeCustomModel");
}
fn mutation(m: Record, q: Record) !bool {
    return std.mem.startsWith(u8, try q.text("mutationId"), try m.text("mutationId"));
}

// CeramicShock (15f1160), ColdFront (15f1500) and GorgonStorm (15f5fa0)
// call ProjectileModel.UpdateCollisionPassList (1519a40) after insertion.
// Preserve the existing sorted, distinct passes and insert the new one.
fn addEffect(e: *Editor, shot: Record, effect: Record) !void {
    try e.append(shot, "behaviors", effect);
    const pass = try effect.int("collisionPass");
    const old = try shot.values("collisionPasses");
    var i: usize = 0;
    while (i < old.len and try old[i].integer() < pass) : (i += 1) {}
    if (i < old.len and try old[i].integer() == pass) return;
    const passes = try e.a.alloc(graph.Value, old.len + 1);
    defer e.a.free(passes);
    @memcpy(passes[0..i], old[0..i]);
    passes[i] = .{ .int = pass };
    @memcpy(passes[i + 1 ..], old[i..]);
    try e.set(shot, "collisionPasses", try e.array(passes, false));
}

fn change(e: *Editor, t: Record, records: []const patch.Link, binding: Binding, targets: []const Text) !void {
    const m = binding.mod;
    switch (binding.kind) {
        .AddAbilityToTowerModModel => return e.append(t, "behaviors", try e.copy(try m.require("abilityModel"))),
        .TinyTornadoesModModel => return @import("knowledge_shots.zig").tornado(e, t, records, m),
        .ProjectilePierceModModel => {
            const floor = try m.int("minTier");
            if (floor > 0) {
                for (try t.values("tiers")) |v| {
                    if (try v.integer() >= floor) break;
                } else return;
            }
        },
        .RecurringRangsModModel => if (!try tierMatches(t, m)) return,
        .RangeModModel => {
            const multiplier = try m.number("multiplier");
            try e.number(t, "range", try t.number("range") * (if (multiplier == 0) 1 else multiplier) + try m.number("additive"));
        },
        .IgnoreBlockersModModel => try e.set(t, "ignoreBlockers", .{ .boolean = true }),
        else => {},
    }
    for (records) |link| {
        const q = link.record;
        errdefer std.log.err("Changing {s} at {d}", .{ q.kind(), q.id });
        switch (binding.kind) {
            .CeramicShockModModel => if (q.is("ProjectileModel")) try addEffect(e, q, try m.require("slowModelToUse")),
            .TargetedPineapplesModModel => if (q.is("WeaponModel") and matches(targets, q))
                try e.append(q, "behaviors", try m.require("checkAirUnitOverTrackScript")),
            .GorgonStormModModel => if (q.is("ProjectileModel") and link.ability != null and src.contains(link.ability.?.name(), "RocketStorm") and src.contains(q.name(), "Blast")) {
                try addEffect(e, q, try m.require("slowModel"));
                try addEffect(e, q, try m.require("moabModifierModel"));
            },
            .PaintStripperModModel => if (q.is("RemoveBloonModifiersModel") and link.projectile != null) {
                const id = link.projectile.?.value("id");
                if (id.is("CamoRemoval") or id.is("StripExplosion")) {
                    const drop = try csv(e.a, try m.text("removeTagsFromExcludeList"));
                    var keep: std.ArrayList(graph.Value) = .empty;
                    tags: for (try q.values("bloonTagExcludeList")) |tag| {
                        for (drop) |blocked| if (tag.is(blocked)) continue :tags;
                        try keep.append(e.a, tag);
                    }
                    try e.set(q, "bloonTagExcludeList", try e.array(keep.items, false));
                }
            },
            .ColdFrontModModel => if (q.is("ProjectileModel") and matches(targets, q)) try addEffect(e, q, try m.require("freeze")),
            .HealthyBananasModModel => if (q.id == t.id and t.value("baseId").is("BananaFarm")) {
                const tiers = try t.values("tiers");
                const tier = try tiers[2].integer();
                if (tier != 3 and tier != 4) return;
                const lives = try e.template("BonusLivesPerRoundModel");
                try e.set(lives, "_name", .{ .string = "HealthyBananas" });
                try e.number(lives, "amount", try m.number(if (tier == 3) "marketplaceLives" else "centralMarketLives"));
                try e.set(lives, "assetId", m.value("displayPath"));
                try e.set(lives, "lifespan", m.value("displayLifespan"));
                try e.append(t, "behaviors", lives);
                return;
            },
            .TCBOOModModel => if (q.is("MonkeyTempleModel")) try e.set(q, "checkForThereCanOnlyBeOne", .{ .boolean = true }),
            .AlternateArcModModel => if (q.is("WeaponModel") and (targets.len == 0 or std.mem.endsWith(u8, targets[0], q.name()))) {
                // AlternateArcModModel.Mutate (15eeac0) clones only the
                // emission. The ordinary shot keeps the original dart count.
                // On MultiEmission (Bloonscrapper) the alternate still
                // exists. Its null emission selects the weapon's own pair.
                var alternate: u32 = 0;
                if (try q.child("emission")) |base| {
                    if (arc(base) or base.is("ParallelEmissionModel")) {
                        const emission = try e.copy(base);
                        try e.set(emission, "_name", .{ .string = "mod" });
                        try e.add(emission, if (arc(base)) "Count" else "count", try m.number("increase"));
                        alternate = emission.id;
                    }
                }
                const alt = try e.template("AlternateProjectileModel");
                try e.set(alt, "_name", m.value("_name"));
                try e.set(alt, "projectile", q.value("projectile"));
                try e.set(alt, "emissionModel", .{ .int = @intCast(alternate) });
                try e.set(alt, "interval", m.value("shotCount"));
                try e.set(alt, "priority", .{ .int = 0 });
                try e.set(alt, "alternateAnimation", .{ .int = -1 });
                try e.append(q, "behaviors", alt);
            },
            .PlacementAreaTypeRangeBuffModModel => if (q.is("PlacementAreaTypeRangeBuffModel")) try e.add(q, "rangeMultiplier", try m.number("rangeBuff")),
            .RangeModModel => if (isAttack(q) and !q.truth("fixedRange") and matches(targets, q))
                try e.number(q, "range", try q.number("range") * try m.number("multiplier") + try m.number("additive")),
            .WeaponReloadPercentageModModel => if (q.is("WeaponModel"))
                try e.increase(q, "rate", -try m.number("multiplier")),
            .WeaponReloadReductionModModel => if (q.is("WeaponModel") and matches(targets, q))
                try e.add(q, "rate", -try m.number("reductionAmount")),
            .ProjectilePierceModModel => if (q.is("ProjectileModel") and matches(targets, q))
                try e.add(q, "pierce", try m.number("amount")),
            // Mutate (15fb4d0) widens the stored float before comparing
            // against a double. A nominal 0.05f is above that cutoff.
            .ProjectileRangePercentageModModel => if (straight(q) or (q.any(&.{ "AgeModel", "AgeRandomModel" }) and extendsAge(try q.number("lifespan"))))
                try e.increase(q, "lifespan", try m.number("percentIncrease")),
            .DamageTypeModModel, .IgnoreImmunityForBloonTypeModModel => if ((q.any(&.{ "DamageModel", "DamageInRingRadiusModel" }) or dot(q)) and matches(targets, q)) {
                const mask = try m.int(if (binding.kind == .DamageTypeModModel) "canHitbloonProperties" else "bloonProperties");
                try e.set(q, "immuneBloonProperties", .{ .int = try q.int("immuneBloonProperties") & ~mask });
            },
            .ProjectileSpeedModModel => {
                if (straight(q) and matches(targets, q)) try e.increase(q, "speed", try m.number("multiplier"));
                if (q.any(&.{ "TrackTargetModel", "TrackTargetWithinTimeModel" }) and matches(targets, q)) try e.increase(q, "turnRate", try m.number("multiplier"));
            },
            .ProjectileTrackTargetModModel => if (q.any(&.{ "TrackTargetModel", "TrackTargetWithinTimeModel" }) and link.projectile != null and matches(targets, link.projectile.?))
                try e.increase(q, "turnRate", try m.number("multiplierTurnRate")),
            .ProjectileRadiusModModel => if (q.is("ProjectileModel") and matches(targets, q))
                try e.number(q, "radius", try q.number("radius") * try m.number("multiplierAmount") + try m.number("additiveAmount")),
            .EmissionArcCountModModel => if (arc(q) and link.weapon != null and weaponName(targets, link.weapon.?))
                try e.add(q, "Count", try m.number("additionalCount")),
            .RetargetIncreaseModModel => if (q.is("RetargetOnContactModel") and link.projectile != null and matches(targets, link.projectile.?)) {
                try e.add(q, "distance", try m.number("amount"));
                try e.add(q, "maxBounces", try m.number("amount"));
            },
            .DamageModifierForTagModModel => if (q.is("ProjectileModel") and matches(targets, q))
                try damageTag(e, q, m),
            .DamageModifierForBloonTypeModModel => if (q.is("DamageModifierForBloonTypeModel") and matches(targets, q)) {
                try e.increase(q, "damageMultiplier", try m.number("percentBonus"));
                try e.add(q, "damageAdditive", try m.number("additiveBonus"));
                if (m.truth("percentMultiplierOverride")) try e.set(q, "damageMultiplier", m.value("percentMultiplierOverride"));
            },
            .RecurringRangsModModel => if (q.is("FollowPathModel")) {
                if (m.truth("newPath")) try e.set(q, "path", m.value("newPath"));
                if (m.truth("newEasePath")) try e.set(q, "easePath", m.value("newEasePath"));
                return;
            },
            .SlowModifierModModel => if (q.any(&.{ "SlowModel", "SlowForBloonModel", "SlowMinusAbilityDurationModel", "SlowOnPopModel" }) and try mutation(m, q)) {
                try e.add(q, "multiplier", try m.number("slowModifier"));
                try e.increase(q, "lifespan", try m.number("durationModifier"));
            },
            .SlowModifierForTagModModel => if (q.is("SlowModifierForTagModel") and std.mem.startsWith(u8, try q.text("tag"), try m.text("tag")))
                try e.set(q, "slowMultiplier", m.value("slowModifier")),
            .FreezeModifierModModel => if (q.is("FreezeModel") and try mutation(m, q)) {
                try e.increase(q, "lifespan", try m.number("durationModifier"));
                try e.add(q, "lifespan", try m.number("durationAdd"));
            },
            .PushBackIncreaseModModel => if (q.is("PushBackModel")) try e.increase(q, "pushAmount", try m.number("amount")),
            .KnockbackModModel => if (q.is("KnockbackModel")) {
                for ([_]Text{ "lightMultiplier", "heavyMultiplier", "moabMultiplier" }) |k| try e.add(q, k, try m.number("percentMultiplierAdded"));
            },
            .WindModModel => if (q.is("WindModel")) try e.add(q, "chance", try m.number("chanceIncrease")),
            .DamageOverTimeModModel => if (dot(q)) {
                try e.number(q, "interval", @max(0.05, try q.number("interval") - try m.number("timeReductionAmount")));
                try e.add(q, "damage", try m.number("damageIncreaseAmount"));
            },
            .IgnoreBlockersModModel => {
                if (q.is("ProjectileModel")) try e.set(q, "ignoreBlockers", .{ .boolean = true });
                if (isAttack(q)) try e.set(q, "attackThroughWalls", .{ .boolean = true });
            },
            .AbilityCooldownTimeModModel => if (q.is("AbilityModel"))
                try e.number(q, "cooldown", @max(0.05, try q.number("cooldown") - try m.number("cooldownTimeReduction"))),
            .AbilityCooldownPercentageModModel => if (q.is("AbilityModel") and matches(targets, q))
                try e.increase(q, "cooldown", -try m.number("cooldownPercentageReduction")),
            .ActivateAttackModModel => if (q.any(&.{ "ActivateAttackModel", "MorphTowerModel", "SwitchDisplayModel" }) and matches(targets, q))
                try e.add(q, "lifespan", try m.number("additionalTime")),
            .IncreaseRangeModModel => if (q.is("IncreaseRangeModel")) try e.add(q, "lifespanFrames", 60 * try m.number("additionalFrames")),
            .AcidPoolModModel => if (q.is("AcidPoolModel") and matches(targets, q)) try e.add(q, "lifespanIfMisses", try m.number("additionalTime")),
            .TurboDurationIncreaseModModel => if (q.any(&.{ "TurboModel", "DetectCamoOnAbilityModel" })) try e.add(q, "lifespan", try m.number("amount")),
            .CreateEffectOnAbilityModModel => if (q.is("CreateEffectOnAbilityModel") and matches(targets, q)) {
                if (try q.child("effectModel")) |fx| try e.add(fx, "lifespan", try m.number("additionalLifespan"));
            },
            .SupportMaxRangeModModel => if (q.has("isGlobal") and q.has("isCustomRadius")) {
                if (targets.len == 0 or src.contains(q.name(), targets[0])) try e.set(q, "isGlobal", .{ .boolean = true });
            },
            .CallToArmsModModel => if (q.is("CallToArmsModel")) try e.add(q, "lifespan", try m.number("additionalTime")),
            .TowerExpireModModel => if (q.is("CreateTowerModel")) {
                const child = try q.require("tower");
                if (try child.behavior("TowerExpireModel")) |timer| {
                    const base = try e.original.record(timer.id);
                    try e.number(timer, "lifespan", try base.number("lifespan") + try m.number("aditionalTimeBonus"));
                }
            },
            .CashPerRoundModModel => if (q.is("PerRoundCashBonusTowerModel")) try e.add(q, "cashPerRound", try m.number("additionalMoney")),
            .LivesModModel => if (q.is("LivesModel")) {
                for ([_]Text{ "minimum", "maximum" }) |k| try e.add(q, k, @trunc(try q.number(k) * try m.number("percentBonus")));
            },
            .CashModModel => if (q.is("CashModel")) {
                for ([_]Text{ "minimum", "maximum" }) |k| try e.increase(q, k, try m.number("percentBonus"));
                try e.add(q, "bonusMultiplier", try m.number("bonusMultiplierBuff"));
            },
            .CashIncreaseModModel => if (q.is("CashIncreaseModel")) {
                try e.add(q, "increase", try m.number("additionalAmount"));
                try e.add(q, "multiplier", try m.number("percentIncrease"));
            },
            .DiscountZoneModModel => if (q.is("DiscountZoneModel") and src.contains(q.name(), try m.text("specificScriptId")))
                try e.add(q, "discountMultiplier", try m.number("additionalMultiplier")),
            .BankModModel => if (q.is("BankModel")) try e.add(q, "capacity", try m.number("additionalCapacity")),
            .ImfLoanModModel => if (q.is("ImfLoanModel")) {
                try e.add(q, "amount", try m.number("additionalLoanAmount"));
                try e.add(q, "incomeRecoveryRate", -try m.number("interestRateDecreaseAmount"));
                if (try q.child("imfLoanCollection")) |collection| {
                    try e.set(collection, "amount", q.value("amount"));
                    try e.set(collection, "collectionRate", q.value("incomeRecoveryRate"));
                }
            },
            .AddAbilityToTowerModModel, .TinyTornadoesModModel => unreachable,
            .EatBloonModModel => if (q.is("EatBloonModel")) try e.add(q, "rbeCapacity", try m.number("additionalTrapAmount")),
        }
    }
}

fn extendsAge(seconds: f32) bool {
    return @as(f64, seconds) > 0.05;
}

test "Lingering Magic includes the nominal three-frame explosion" {
    try std.testing.expect(extendsAge(0.05));
    try std.testing.expect(!extendsAge(0.049999997));
}
