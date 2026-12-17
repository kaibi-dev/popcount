//! Geraldo's shop is a separate inventory. Items reference sub-towers and
//! projectiles directly. They never consume regular tower family slots.
const std = @import("std");
const out = @import("output.zig");
const Record = @import("graph.zig").Record;
const Compiler = @import("compiler.zig").Compiler;
const Text = out.Text;
const Node = out.Node;

// Shot.inherit_camo is propagated to the blades created on interval.
fn sync(a: std.mem.Allocator, raw: *Node) !void {
    const remaining = try out.without(a, raw.get("behaviors"), "SyncCamoDetectionWithTowerModel");
    try out.put(a, raw, "behaviors", remaining);
    if (raw.get("triggers").nonempty()) for (try out.rows(raw, "triggers")) |*q| try sync(a, try out.field(q, "shot"));
}

fn projectile(c: *const Compiler, p: Record, e: ?Record) !Node {
    errdefer std.log.err("Shop projectile {s} [{d}]", .{ p.name(), p.id });
    var raw = try c.shot(p, e, 0);
    try sync(c.a, &raw);
    return @import("projectile.zig").resolve(c.a, raw, 0);
}

fn tower(c: *const Compiler, shop: *Node, item: *Node, level: i32, t: Record) !void {
    const a = c.a;
    errdefer std.log.err("Shop tower {s} [{d}]", .{ t.name(), t.id });
    const foot = try t.behavior("CircleFootprintModel");
    const hidden = t.truth("ignoreTowerForSelection");
    var row = try out.node(a, .{
        .level = level,
        .tower = t.name(),
        .sell = t.value("sellbackModifierAdd"),
        .radius = if (hidden) @as(f32, 0) else if (foot) |f| try f.number("radius") else try t.number("radius"),
        .selectable = !hidden,
    });
    if (try t.behavior("TowerExpireModel")) |q| try out.put(a, &row, "rounds", q.value("rounds"));
    if (try t.behavior("ParagonSacrificeBonusModel")) |q| try out.put(a, &row, "power", q.value("bonus"));
    if (try t.behavior("IncreaseTowerWorthOverRoundsModel")) |q| try out.put(a, shop, "worth", .{
        .rates = .{ q.value("bracket1PercentPerRound"), q.value("bracket2PercentPerRound"), q.value("bracket3PercentPerRound") },
        .brackets = .{ q.value("bracket2Round"), q.value("bracket3Round") },
    });
    if (try t.behavior("WindyZoneModel")) |q| {
        const f = try q.only("filters") orelse return error.UnknownIdolFilter;
        if (!f.is("FilterInvisibleModel") or !f.truth("isActive") or q.truth("affectMoab")) return error.UnknownIdolFilter;
        try out.put(a, &row, "wind", .{
            .range = t.value("range"),
            .min = q.value("distanceMin"),
            .max = q.value("distanceMax"),
            .chance = q.value("chance"),
            .period = q.value("oneInHowMany"),
            .speed = q.value("speedMultiplier"),
            .stun = .{ try q.frames("stunDurationMoab"), try q.frames("stunDurationBfb"), try q.frames("stunDurationZomg") },
        });
    }
    if (try t.behavior("CreateProjectileOnTowerDestroyModel")) |q| {
        if ((try q.values("conditions")).len != 0) return error.UnknownIdolTrigger;
        try out.put(a, &row, "shot", try projectile(c, try q.require("projectileModel"), try q.child("emissionModel")));
    }
    if (t.value("baseId").is("ShootyTurret") or t.value("baseId").is("HotSauceCreature") or t.value("baseId").is("WererabbitTower") or t.value("baseId").is("GenieBottle")) {
        var unit = try @import("air.zig").deploy(c, t);
        // These expire on round boundaries, even when their parent survives.
        try out.put(a, &unit, "duration", 0);
        try out.put(a, &row, "unit", unit);
    }
    try out.append(a, item, "versions", row);
}

pub fn project(c: *const Compiler) !Node {
    const a = c.a;
    var shop = out.object();
    var it = try c.g.root().children("geraldoItemModels");
    while (try it.next()) |q| {
        errdefer std.log.err("Shop item {s}", .{q.name()});
        var item = try out.node(a, .{
            .name = q.name(),
            .cost = c.rules.upgradeCost(try q.int("cost")),
            .level = q.value("levelUnlockedAt"),
            .initial = q.value("startingQuantity"),
            .max = q.value("maxQuantity"),
            .rounds = q.value("roundsToReplenish"),
            .add = q.value("amountToReplenish"),
            .unique = q.value("onlyReplenishIfNonePlaced"),
            .between = q.value("canBeActivatedBetweenRounds"),
            .limit = q.value("maxPurchases"),
            .blocked = q.value("blockPurchaseIfTowerPlaced"),
            .banned = try q.values("bannedForModesList"),
            .versions = out.array(a),
        });
        if (q.truth("towerId")) try tower(c, &shop, &item, 0, try c.towers.get(try q.text("towerId")));
        var it_b = try q.children("behaviorModels");
        while (try it_b.next()) |b| {
            if (b.is("GeraldoUpgradeTowerModel")) {
                try tower(c, &shop, &item, try b.int("level"), try c.towers.get(try b.text("towerId")));
            } else if (b.is("GeraldoCreateProjectileModel")) {
                try out.put(a, &item, "rotate", b.value("randomRotation"));
                try out.append(a, &item, "versions", .{ .level = 0, .shot = try projectile(c, try b.require("projectileModel"), null) });
                var upgrades = try b.children("projectileModelUpgrades");
                for (try b.values("projectileModelUpgradeAtLevels")) |level| {
                    try out.append(a, &item, "versions", .{ .level = level, .shot = try projectile(c, try upgrades.next() orelse return error.MissingShopItem, null) });
                }
                if (try upgrades.next() != null) return error.MissingShopItem;
            } else if (b.is("JarOfPicklesBehaviorModel")) {
                try out.put(a, &shop, "pickles", try out.fields(a, b, &.{ "attackSpeedScale", "damageIncrease", "rounds", "bonusFortDamageAt", "bonusFortDamageAtV2", "bonusFortDamage", "bonusFortDamageV2" }));
            } else if (b.is("SharpeningStoneBehaviorModel")) {
                try out.put(a, &shop, "stone", try out.fields(a, b, &.{ "pierceIncrease", "sharpProperty", "bonusPierceAtLevel", "bonusPierce", "rounds" }));
            } else if (b.is("SeeInvisibilityPotionBehaviorModel")) {
                try out.put(a, &shop, "potion", try out.fields(a, b, &.{ "rounds", "upgradeV2At", "roundsUpgradedTo", "upgradedRangeScale", "upgradeV3At", "bonusCamoDamage" }));
            } else if (b.is("FertilizerBehaviorModel")) {
                try out.put(a, &shop, "fertilizer", try out.fields(a, b, &.{ "rounds", "cashScale", "path1TierLimit", "path2TierLimit", "path3TierLimit" }));
            } else if (b.is("RejuvPotionBehaviorModel")) {
                try out.put(a, &shop, "heal", b.value("livesGained"));
            } else if (b.is("BottleHotSauceBehaviorModel")) {
                try tower(c, &shop, &item, 0, try c.towers.get("HotSauceCreatureTower"));
                try tower(c, &shop, &item, try b.int("v2At"), try c.towers.get("HotSauceCreatureTowerV2"));
            } else if (b.is("PetRabbitBehaviorModel")) {
                const base = try b.require("petRabbitBaseTowerModel");
                const merge = try base.behavior("PetRabbitMergeModel") orelse return error.MissingRabbit;
                try out.put(a, &shop, "rabbits", merge.value("mergeAmountRequired"));
                try out.put(a, &shop, "rabbitRadius", base.value("radius"));
                const rabbit = try c.towers.get(try merge.text("wererabbitTowerId"));
                const attack = try rabbit.behavior("AttackModel") orelse return error.MissingRabbit;
                const target = try attack.behavior("TargetWererabbitModel") orelse return error.MissingRabbit;
                try out.put(a, &shop, "rabbitIdle", try target.frames("timeUntilIdle"));
                try tower(c, &shop, &item, 0, rabbit);
            } else if (b.is("GeraldoChangeTowerBehaviorModel")) {
                try out.put(a, &shop, "cape", .{
                    .base = b.value("targetTowerBaseId"),
                    .change = b.value("resultingTowerName"),
                    .tiers = .{ b.value("path1TierMax"), b.value("path2TierMax"), b.value("path3TierMax") },
                    .limit = .{ b.value("resultingPath1TierMax"), b.value("resultingPath2TierMax"), b.value("resultingPath3TierMax") },
                });
            } else if (!std.mem.startsWith(u8, b.kind(), "CreateSound") and !std.mem.startsWith(u8, b.kind(), "CreateEffect")) {
                std.log.err("Unrecognized item effect {s}", .{b.kind()});
                return error.UnknownShopItem;
            }
        }
        try out.append(a, &shop, "items", item);
    }
    return shop;
}
