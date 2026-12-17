//! Round production schedules, banks and tower-specific income modifiers.
const std = @import("std");
const out = @import("output.zig");
const graph = @import("graph.zig");
const Compiler = @import("compiler.zig").Compiler;
const Record = graph.Record;
const Node = out.Node;

pub fn nearest(seconds: f32) i32 {
    return @intFromFloat(@import("../catalog/model.zig").roundEven(seconds * 60));
}

pub fn farm(c: *const Compiler, t: Record) !Node {
    const a = c.a;
    var it = try t.list();
    while (try it.next()) |attack| {
        if (!attack.is("AttackModel")) continue;
        const random = try attack.behavior("RandomPositionBasicModel") orelse continue;
        const w = try attack.only("weapons") orelse return error.MissingProduction;
        const schedule = try w.behavior("EmissionsPerRoundFilterModel") orelse return error.MissingProduction;
        const p = try w.require("projectile");
        const cash = try p.behavior("CashModel") orelse return error.MissingProduction;
        var row = try out.node(a, .{
            .count = schedule.value("count"),
            .interval = nearest(try w.number("rate")),
            .radius = .{ random.value("minRadius"), random.value("maxRadius") },
            .border = random.value("mapBorder"),
            .low = cash.value("minimum"),
            .high = cash.value("maximum"),
            .bonus = cash.value("bonusMultiplier"),
            .salvage = cash.value("salvage"),
            .eject = w.value("ejectZ"),
        });
        if (try t.behavior("BankModel")) |b| {
            const deposits = c.selection.bank_deposits;
            try out.put(a, &row, "bank", .{
                .capacity = b.value("capacity"),
                .interest = b.value("interest"),
                .auto = b.value("autoCollect"),
                .deposit = if (try @import("knowledge.zig").Selection.targets(t, deposits)) try deposits.?.number("depositPercent") else @as(f32, 0),
            });
        }
        if (try p.behavior("PickupModel")) |pickup| {
            const age = try p.behavior("AgeModel") orelse return error.MissingAge;
            const travel = try p.behavior("ArriveAtTargetModel") orelse return error.MissingArrival;
            try out.extend(a, &row, .{
                .collect = pickup.value("collectRadius"),
                .delay = nearest(try pickup.number("delay")),
                .duration = nearest(try age.number("lifespan")),
                .arrival = .{ .time = travel.value("timeToTake"), .speed = travel.value("altSpeed"), .expire = false, .samples = try travel.values("curveSamples") },
            });
        }
        return row;
    }
    return error.MissingProduction;
}

pub fn apply(c: *const Compiler, t: Record, b: Record, traits: *Node, commerce: *Node) !bool {
    const a = c.a;
    if (b.is("BankModel") and traits.has("farm")) {
        return true;
    } else if (b.is("AddFreeTowerAfterRoundsModel")) {
        try out.put(a, traits, "city", .{ .tower = b.value("towerId"), .after = b.value("rounds"), .periodic = true });
    } else if (b.is("CashPerTowerInMakeshiftAreaModel")) {
        try out.put(a, traits, "cashPerOccupant", b.value("cashAmount"));
    } else if (b.is("MonkeyCityModel")) {
        try out.put(a, traits, "city", .{ .tower = b.value("towerId"), .after = b.value("roundsTillMultiplier") });
    } else if (b.is("MonkeyopolisUpgradeCostModel")) {
        try out.put(a, traits, "absorption", .{ .tower = b.value("towerFilter"), .path = b.value("path"), .amount = c.rules.upgradeCost(try b.int("costPerFarm")) });
    } else if (b.is("MonkeyopolisModel")) {
        try out.put(a, traits, "opolis", .{ .tower = b.value("filterTower"), .threshold = b.value("valueRequiredForCrate"), .base = b.value("baseIncome"), .value = b.value("cashFromCrate"), .count = b.value("cratesPerRound") });
        try out.put(a, traits, "farm", try farm(c, t));
    } else if (b.is("CashIncreaseModel") and t.value("baseId").is("MonkeyVillage") and !b.truth("increase")) {
        try out.put(a, traits, "cashBoost", b.value("multiplier"));
    } else if (b.is("PerRoundCashBonusTowerModel") and !b.truth("cashRoundBonusMultiplier")) {
        try out.put(a, traits, "roundCash", b.value("cashPerRound"));
    } else if (b.is("BonusLivesPerRoundModel")) {
        try out.put(a, traits, "roundLives", b.value("amount"));
    } else if (b.is("SkimBloonsModel")) {
        try out.put(a, traits, "skim", b.value("skimAmount"));
    } else if (b.is("LifeRegenModel")) {
        try out.put(a, traits, "regeneration", .{ .amount = b.value("regenAmount"), .extra = b.value("overRegenAmount") });
    } else if (b.is("MerchantShipModel")) {
        try out.put(a, commerce, "merchant", true);
    } else if (b.is("FlagshipAttackSpeedIncreaseModel") and b.truth("isGlobalRange")) {
        const field = if (!b.truth("onlyAffectParagon")) "flagship" else if (b.truth("dontAffectSelf")) "navalParagon" else return false;
        try out.put(a, commerce, field, b.value("attackSpeedIncrease"));
    } else if (b.is("CentralMarketBuffModel") and b.truth("isGlobalRange")) {
        try out.put(a, commerce, "market", .{ .multiplier = b.value("multiplier"), .limit = b.value("maxStackCount") });
    } else if (b.is("TradeEmpireBuffModel") and b.truth("isGlobalRange")) {
        try out.put(a, commerce, "empire", .{
            .limit = b.value("maxMerchantmanCapBonus"),
            .damage = b.value("damageBuff"),
            .merchant = b.value("cashPerRoundPerMechantship"),
            .favoured = b.value("cashPerRoundPerFavouredTrades"),
            .ceramic = b.value("ceramicDamageBuff"),
            .moab = b.value("moabDamageBuff"),
        });
    } else if (b.is("CashbackZoneModel") and !b.truth("isGlobalRange")) {
        if (commerce.has("additional")) return error.UnsupportedCashback;
        try out.put(a, commerce, if (commerce.has("cashback")) "additional" else "cashback", .{ .group = b.value("groupName"), .targets = try b.values("baseIdsArray"), .value = b.value("cashbackZoneMultiplier"), .limit = b.value("maxStacks"), .cap = b.value("cashbackMaxPercent") });
    } else if (b.is("BananaCentralBuffModel")) {
        try out.put(a, traits, "central", b.value("multiplier"));
    } else if (b.is("CollectCashZoneModel") and (b.truth("useTowerRange") or t.value("baseId").is("BananaFarmerPro")) and !b.truth("onlyAttractsCamo")) {
        try out.put(a, traits, "collectCash", true);
        try out.put(a, traits, "collection", try @import("pro_powers.zig").collection(a, b));
    } else if (b.is("DiscountZoneModel") and !b.truth("filters") and !b.truth("upgradeId") and (!b.truth("towerBaseIds") or b.value("towerBaseIds").is("BananaFarm"))) {
        try out.append(a, traits, "discounts", .{
            .amount = b.value("discountMultiplier"),
            .limit = b.value("stackLimit"),
            .name = b.value("stackName"),
            .low = b.value("tierMin"),
            .high = if (b.truth("tierCap")) b.value("tierCap") else graph.Value{ .int = 5 },
            .self = b.value("affectSelf"),
            .everywhere = b.value("isGlobal"),
            .targets = try b.values("towerBaseIdList"),
        });
    } else return false;
    return true;
}
