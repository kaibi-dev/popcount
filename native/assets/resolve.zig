//! Bind weapons to attacks. Keep alternate, bonus, paired and focus weapons
//! separate. Reject an unresolved active weapon as a unit with its tower.
const std = @import("std");
const src = @import("source.zig");
const out = @import("output.zig");
const projectile = @import("projectile.zig");
const kinds = @import("behaviors.zig");
const member = kinds.member;
const truth = out.truth;
const eq = src.eq;
const Text = out.Text;
const Node = out.Node;
const Allocator = std.mem.Allocator;

fn known(key: Text, w: Node, t: Node) !bool {
    const traits = t.get("traits");
    if (member(&.{ "EjectEffectModel", "CreateSoundOnProjectileCreatedModel", "IgnoreThrowMarkerModel" }, key)) return true;
    if (w.has("salvo") and member(&.{ "OffsetModel", "AlternateAnimationModel", "ThrowMarkerOffsetModel", "FlipFollowPathModel", "BurstWeaponBehaviorModel", "BurstWeaponIncreasingArcBehaviorModel", "FireAlternateWeaponModel", "FireWhenAlternateWeaponIsReadyModel", "FilterTargetAngleFilterModel", "RandomRotationWeaponBehaviorModel" }, key)) return true;
    if (w.has("weaponRules") and member(&.{ "RandomAngleOffsetModel", "CritMultiplierModel", "WeaponRateMinModel", "VagrantWeaponBehaviorModel", "StandoffModel", "BloonDistanceRateBonusModel", "CritRollWithDistanceModel", "CritRollModel", "LineEffectModel", "LifeBasedAttackSpeedModel", "LeakDangerAttackSpeedModel", "PierceFromLivesGainedModel", "UseAttackRotationModel", "EjectEffectWithOffsetsModel", "AlternatingEjectEffectModel", "CycleAnimationModel", "ZeroRotationModel", "EjectAnimationModel", "RateBasedAnimationOffsetModel", "SwitchAnimStateForBloonTypeModel", "CheckAdoraCanFireModel" }, key)) return true;
    if (truth(traits.get("air")) and member(&.{ "FireFromAirUnitModel", "AnimateAirUnitOnFireModel", "ResetRateOnInitialiseModel", "SetTriggerOnAirUnitFireModel", "CheckAirUnitOverTrackModel" }, key)) return true;
    if (member(&.{ "CheckTempleCanFireModel", "UseParentEjectModel" }, key)) return truth(traits.get("temple")) or src.has(try t.value(Text, "BaseId", ""), "Spectre");
    if (truth(w.get("mixture")) and eq(key, if (truth(w.get("mixture").get("acid"))) "AcidicMixtureModel" else "BerserkerBrewModel")) return true;
    if (eq(key, "MagusPerfectusGraveyardModel")) return w.has("manaChange");
    if (eq(key, "SpinModel")) return w.has("spin");
    if (eq(key, "BananaPeelLimitProjectileModel")) return truth(traits.get("farmer").get("peels"));
    if (eq(key, "NecroEmissionFilterModel")) return truth(w.get("undead")) or (truth(w.get("rail")) and truth(traits.get("grave")));
    if (eq(key, "CreateTypedTowerCurrentIndexModel")) return (try w.get("sentry").items("options")).len == 4;
    if (eq(key, "PauseOtherAttacksModel")) return truth(w.get("pauseOthers"));
    if (eq(key, "LimitByHauntSpellModel")) return traits.has("corvus");
    if (eq(key, "PsiLimitProjectileModel")) return truth(w.get("psi"));
    if (eq(key, "SubTowerFilterModel")) return truth(w.get("ward")) or truth(w.get("carrier"));
    if (eq(key, "GreatWhiteLimitProjectileModel")) return truth(w.get("sharkLauncher"));
    if (eq(key, "JungleVineLimitProjectileModel")) return truth(w.get("vineLimit")) and w.get("vineAge").exists();
    if (eq(key, "TheBlazingSunModel")) return truth(w.get("weaponRules").get("heat"));
    return truth(w.get("trap")) and member(&.{ "LimitProjectileModel", "ZeroRotationModel" }, key);
}

fn checkTarget(t: Node, attack: Node, w: Node, from_air: bool) !void {
    if (truth(w.get("scrapper")) and !truth(t.get("traits").get("scrapper"))) return error.MissingScrapper;
    if (try w.flag("fireWithoutTarget") and !(from_air or w.has("carrier") or truth(attack.get("submerged")) or truth(attack.get("orbit")) or w.has("spin") or attack.get("name").is("AttackModel_SabotageAttack_") or attack.get("name").is("AttackModel_CamoRemovalAttack_")) or
        !w.has("weaponRules") and (truth(w.get("startInCooldown")) or truth(w.get("customStartCooldownFrames"))) or
        (w.has("salvo") and !w.get("salvo").exists()) or truth(attack.get("specificSource")) and !w.has("emitters") or
        (attack.has("targetFilter") and !attack.get("targetFilter").exists()) or (truth(attack.get("framesBeforeRetarget")) and !truth(w.get("ward")) and !attack.get("trackOffset").exists()) or
        truth(attack.get("disabled")) or (!truth(t.get("targets")) and !try randomTarget(attack, w))) return error.UnsupportedAttack;
    for (try t.items("targets")) |name| {
        const key = try name.string();
        if (member(&.{ "First", "Last", "Close", "Strong", "Elite", "Submerge", "TargetIndependant" }, key)) continue;
        if (member(&kinds.air, key) and truth(t.get("traits").get("air"))) continue;
        if (member(&kinds.track, key) and attack.get("trackOffset").exists()) continue;
        if (member(&kinds.point, key)) {
            // A secondary RandomPosition sentry spawner supplies its own
            // target even when the primary weapon follows the pointer.
            if (truth(attack.get("turnRate")) or attack.get("trackOffset").exists() or w.get("sentry").exists()) continue;
            for (try t.items("attacks")) |candidate| {
                if (truth(candidate.get("selectPoint"))) break;
            } else return error.MissingAim;
            continue;
        }
        return error.UnsupportedTarget;
    }
    for (try w.items("weaponBehaviors")) |name| if (!try known(try name.string(), w, t)) return error.UnknownWeaponBehavior;
}

fn otherwise(n: Node, key: Text, fallback: Node) Node {
    return if (n.has(key)) n.get(key) else fallback;
}
fn zero(n: Node, key: Text) Node {
    return otherwise(n, key, out.integral(0));
}

// A single provider owns its priority even when the tower offers several.
// With multiple providers the current tower selection still controls the attack.
fn fixedTarget(behaviors: Node) !?Text {
    var target: ?Text = null;
    inline for (.{ "First", "Last", "Close", "Strong" }) |mode| {
        if (try behaviors.hasString("Target" ++ mode ++ "Model") or try behaviors.hasString("Target" ++ mode ++ "PrioCamoModel")) {
            if (target != null) return null;
            target = mode;
        }
    }
    return target;
}

test "sole attack provider overrides the tower selection" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const strong = try Node.parse(a, "[\"RotateToTargetModel\",\"TargetStrongModel\"]");
    try std.testing.expectEqualStrings("Strong", (try fixedTarget(strong)).?);
    const choice = try Node.parse(a, "[\"TargetFirstModel\",\"TargetStrongModel\"]");
    try std.testing.expect(try fixedTarget(choice) == null);
}

pub fn weapon(a: Allocator, tower: Node, attack: Node, input: Node) anyerror!Node {
    return single(a, tower, attack, input, 0);
}

// RandomTarget.GetTarget (1108fb0) selects a bloon without exposing a
// player-selectable target mode on the tower.
fn randomTarget(attack: Node, w: Node) !bool {
    return w.get("trojan").exists() and try attack.get("behaviors").hasString("RandomTargetModel");
}

fn single(a: Allocator, t: Node, attack: Node, input: Node, depth: u8) anyerror!Node {
    if (depth > 8) return error.RecursiveWeapon;
    var w = input;
    if (try randomTarget(attack, w)) {
        w = try out.copy(a, w);
        try out.extend(a, &w, .{ .behaviors = try out.without(a, w.get("behaviors"), "AddBehaviorToBloonModel"), .weaponBehaviors = try out.without(a, w.get("weaponBehaviors"), "RandomRateModel") });
    }
    if (w.get("alternates").nonempty()) {
        var primary = try out.copy(a, w);
        out.remove(&primary, "alternates");
        const actions = try out.without(a, w.get("weaponBehaviors"), "AlternateProjectileModel");
        try out.put(a, &primary, "weaponBehaviors", actions);
        var first = try single(a, t, attack, primary, depth + 1);
        for (try w.items("alternates")) |alt| {
            var payload = try out.copy(a, alt.get("shot"));
            try out.put(a, &payload, "weaponBehaviors", actions);
            try out.append(a, &first, "alternates", .{
                .interval = alt.get("interval"),
                .priority = alt.get("priority"),
                .shot = try single(a, t, attack, payload, depth + 1),
            });
        }
        return first;
    }
    if (w.get("other").exists()) {
        var primary = try out.copy(a, w);
        out.remove(&primary, "other");
        var result = try single(a, t, attack, primary, depth + 1);
        try out.put(a, &result, "other", try single(a, t, attack, w.get("other"), depth + 1));
        return result;
    }
    for ([_]Text{ "bonusProjectile", "alternate" }) |key| {
        const link = w.get(key);
        if (!truth(link)) continue;
        const bonus = eq(key, "bonusProjectile");
        const actions = try out.without(a, w.get("weaponBehaviors"), if (bonus) "BonusProjectileAfterIntervalModel" else "AlternateProjectileModel");
        var primary = try out.copy(a, w);
        try out.put(a, &primary, key, null);
        try out.put(a, &primary, "weaponBehaviors", actions);
        var secondary = try out.copy(a, if (bonus) link.get("shot") else link);
        try out.put(a, &secondary, "weaponBehaviors", actions);
        var first = try single(a, t, attack, primary, depth + 1);
        const other = try single(a, t, attack, secondary, depth + 1);
        if (bonus) {
            var spec = try out.copy(a, link);
            try out.put(a, &spec, "shot", other);
            try out.put(a, &first, key, spec);
        } else try out.put(a, &first, key, other);
        return first;
    }
    if (w.get("emission").is("MultiEmissionModel")) {
        if (!truth(w.get("paired"))) return error.MissingPair;
        var primary = try out.copy(a, w);
        try out.extend(a, &primary, .{ .emission = "SingleEmissionModel", .paired = null });
        var first = try single(a, t, attack, primary, depth + 1);
        for (kinds.flight) |handler| out.remove(&primary, handler.field);
        try out.update(a, &primary, w.get("paired"));
        try out.put(a, &first, "paired", try single(a, t, attack, primary, depth + 1));
        return first;
    }
    const actions = w.get("weaponBehaviors");
    const air = try actions.hasString("FireFromAirUnitModel");
    if (try actions.hasString("GreatWhiteLimitProjectileModel")) {
        for (try w.items("triggers")) |trigger| {
            if (truth(trigger.get("shot").get("shark"))) {
                w = try out.copy(a, w);
                try out.put(a, &w, "sharkLauncher", true);
                break;
            }
        }
    }
    try checkTarget(t, attack, w, air);
    var shot = try projectile.resolve(a, w, 0);
    if (w.has("carrier") and try t.get("traits").flag("syncPriority")) try out.put(a, &shot, "syncPriority", true);
    if (!air) if (try fixedTarget(attack.get("behaviors"))) |mode| try out.put(a, &shot, "fixedTarget", mode);
    if (truth(w.get("scrapper"))) try out.put(a, &shot, "scrapSpread", t.get("traits").get("scrapper").get("spread"));
    if (air and try attack.flag("rotateAirUnit")) try out.put(a, &shot, "rotateAirUnit", .{ .center = attack.get("priority").exists() });
    if (try attack.flag("rotateDuringThrow")) try out.put(a, &shot, "rotateDuringThrow", true);
    if (try attack.flag("useMainRotation")) try out.put(a, &shot, "useMainRotation", true);
    if (attack.has("independentRotation")) try out.put(a, &shot, "attackOrigin", .{
        .offset = .{ zero(attack, "offsetX"), zero(attack, "offsetY") },
        .independent = try attack.flag("independentRotation"),
        .eject = try w.flag("useAttackPosition"),
    });
    if (truth(w.get("psi"))) {
        if (attack.get("elite").exists()) try out.put(a, &shot, "fixedTarget", "Elite");
        if (attack.get("preference").nonempty()) {
            try out.put(a, &shot, "fixedTarget", "First");
            try out.put(a, &shot, "preference", attack.get("preference"));
        }
    }
    const salvo = w.get("salvo");
    if (salvo.exists()) try out.update(a, &shot, salvo);
    if (salvo.get("line").nonempty()) {
        var line = try out.copy(a, salvo.get("line"));
        for ([_]Text{ "first", "end" }) |key| if (line.has(key)) {
            try out.put(a, &line, key, try projectile.resolve(a, line.get(key), 0));
        };
        try out.put(a, &shot, "line", line);
    }
    if (try attack.flag("orbit")) try out.put(a, &shot, "orbit", true);
    if (attack.has("orbitDisplay")) try out.put(a, &shot, "orbitDisplay", attack.get("orbitDisplay"));
    if (attack.has("gateMana")) try out.extend(a, &shot, .{ .gateMana = attack.get("gateMana"), .manaChange = zero(w, "manaChange") });
    const rotation = air or attack.has("independentRotation") or try attack.get("behaviors").hasString("RotateToTargetModel");
    const sees = try shot.flag("camo");
    if (try attack.flag("inactiveCamoFilter")) try out.put(a, &shot, "inactiveCamoFilter", true);
    try out.put(a, &shot, "checkEject", !air and !try attack.get("behaviors").hasString("CheckTargetsWithoutOffsetsModel"));
    try out.extend(a, &shot, .{ .targets = t.get("targets"), .range = t.get("range"), .totem = try attack.flag("totem"), .attackName = attack.get("name"), .minimumRange = zero(attack, "minimum"), .gatedBy = attack.get("gatedBy"), .fixedRange = try attack.flag("fixedRange"), .turnRate = zero(attack, "turnRate"), .aimHeight = zero(attack, "aimHeight"), .trackOffset = attack.get("trackOffset"), .onlyActivePaths = try attack.flag("onlyActivePaths"), .trackFallback = try attack.flag("trackFallback"), .selectPoint = try attack.flag("selectPoint"), .pointOnly = try attack.flag("pointOnly"), .closest = try attack.flag("closest"), .submerged = attack.get("submerged"), .randomRotation = try actions.hasString("RandomRotationWeaponBehaviorModel"), .fromAir = air, .priority = attack.get("priority"), .elite = attack.get("elite"), .camo = !truth(otherwise(attack, "targetInvisible", w.get("invisible"))), .seesCamo = sees, .targetFilter = attack.get("targetFilter"), .attackRange = otherwise(attack, "range", t.get("range")), .throughWalls = try attack.flag("attackThroughWalls"), .mount = zero(attack, "mount"), .shared = try attack.flag("shared"), .shareSight = try attack.flag("shareSight"), .suppliesRange = try attack.value(bool, "suppliesRange", true), .gridRange = zero(attack, "gridRange"), .animationOffsetFrames = try w.value(i32, "animationOffsetFrames", 0), .rotates = rotation, .isGlobalRange = t.get("isGlobalRange"), .upgrades = out.array(a) });
    return shot;
}

pub fn profile(a: Allocator, t: Node) !Node {
    if (try t.flag("blockSelling")) return error.RestrictedTower;
    var traits = if (t.has("traits")) try out.copy(a, t.get("traits")) else out.object();
    const farm = truth(traits.get("farm"));
    const swap = traits.get("weaponSwap");
    var rows: std.ArrayList(Node) = .empty;
    var active = false;
    var focus = Node{};
    if (!farm) for (try t.items("attacks")) |attack| {
        for (try attack.items("weapons")) |w| {
            const changes = swap.exists() and (!truth(swap) or try swap.hasString(try w.str("weaponId"))) and !w.get("weaponId").is("AntiCamoWeapon");
            const result = try weapon(a, t, attack, w);
            if (changes and active) {
                focus = result;
                continue;
            }
            active = active or changes;
            try rows.append(a, result);
        }
    };
    if (traits.has("pets")) {
        var pets = out.array(a);
        for (try traits.items("pets")) |pet| {
            var shot = try out.copy(a, pet.get("attack"));
            try out.extend(a, &shot, .{ .range = t.get("range"), .targets = t.get("targets") });
            try rows.append(a, shot);
            var stats = try out.copy(a, pet);
            out.remove(&stats, "attack");
            try out.add(a, &pets, stats);
        }
        try out.put(a, &traits, "pets", pets);
    }
    if (rows.items.len == 0) {
        const power = std.meta.stringToEnum(@import("../catalog/types/power_inventory.zig").Kind, try t.value([]const u8, "BaseId", ""));
        // ChimpsModModel.Mutate (147d025) keeps the per-round behavior
        // with a zero payout. It still identifies an unarmed income tower.
        if (!(power != null and power.?.tower()) and !traits.has("drones") and !farm and !traits.get("roundCash").exists() and (!truth(traits.get("buffs")) or !t.get("BaseId").is("MonkeyVillage"))) return error.NoWeapon;
        try rows.append(a, try out.node(a, .{ .unarmed = true, .targets = if (traits.has("drones")) t.get("targets") else out.array(a), .range = t.get("range"), .camo = try traits.get("drones").get("unit").get("attack").flag("camo"), .rate = 1, .damage = 0, .pierce = 1, .stationary = true, .lifespanFrames = 1, .projectileRadius = 0, .upgrades = out.array(a) }));
    }
    // A secondary can fire only when its partner sends the ready signal.
    var retained: std.ArrayList(Node) = .empty;
    for (rows.items) |row| {
        if (truth(row.get("requires"))) {
            const signal = try row.read(i32, "requires");
            for (rows.items) |other| {
                if (try other.value(i32, "enables", 0) == signal) break;
            } else continue;
        }
        try retained.append(a, row);
    }
    if (retained.items.len == 0) return error.NoWeapon;
    var first = retained.items[0];
    if (retained.items.len > 1) try out.put(a, &first, "additional", retained.items[1..]);
    if (truth(t.get("remainingBehaviors"))) try out.put(a, &first, "remainingBehaviors", t.get("remainingBehaviors"));
    if (focus.exists()) try out.put(a, &traits, "focusWeapon", focus);
    if (t.has("traits") or traits.nonempty()) try out.put(a, &first, "traits", traits);
    return first;
}

test "CHIMPS preserves zero-valued income behaviors without accepting missing ones" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const t = try out.node(a, .{ .BaseId = "Benjamin", .range = 20, .traits = .{ .roundCash = 0 } });
    try std.testing.expect(try (try profile(a, t)).flag("unarmed"));
    try std.testing.expectError(error.NoWeapon, profile(a, try out.node(a, .{ .BaseId = "Benjamin" })));

    const attack = try out.node(a, .{ .behaviors = [_]Text{"RandomTargetModel"} });
    try std.testing.expect(try randomTarget(attack, try out.node(a, .{ .trojan = 0 })));
    try std.testing.expect(!try randomTarget(attack, out.object()));
}

/// Only known, explicit coverage gaps can make a model unavailable.
/// Schema and allocation failures still abort the catalog build.
pub fn unsupported(e: anyerror) bool {
    return switch (e) {
        error.InvalidProjectile, error.MissingProjectileBehavior, error.UnknownProjectileBehavior, error.IncompleteProjectile, error.UnsupportedCleanse, error.InvalidCollisionFilter, error.IncompleteTrigger, error.IncompleteMutation, error.NoProjectileCollision, error.UnknownEmission, error.ZeroPierce, error.InvalidTrigger, error.InertProjectile, error.InvalidTravelTime, error.InvalidLifetime, error.MissingScrapper, error.UnsupportedAttack, error.MissingAim, error.UnsupportedTarget, error.UnknownWeaponBehavior, error.MissingPair, error.RestrictedTower, error.NoWeapon => true,
        else => false,
    };
}
