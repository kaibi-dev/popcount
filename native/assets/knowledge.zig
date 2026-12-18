//! Apply explicitly selected knowledge from GameModel.allKnowledge. Attribute
//! tower modifiers through ApplyModModel targets in model order.
const std = @import("std");
const src = @import("source.zig");
const graph = @import("graph.zig");
const out = @import("output.zig");
const rules = @import("rules.zig");
const csv = @import("scene.zig").csv;
const less = @import("../ingest/digest.zig").less;
const Text = src.Text;
const Node = out.Node;
const Record = graph.Record;
const Allocator = std.mem.Allocator;
const eq = src.eq;

const modifiers = @import("modifiers.zig");

pub const Selection = struct {
    air: @import("air_knowledge.zig").Selection = .{},
    hero: @import("hero_knowledge.zig").Selection = .{},
    powers: @import("power_inventory.zig").Selection = .{},
    source: *const graph.Graph,
    names: []const Text,
    shield: f32 = 0,
    max_shield: f32 = 0,
    recharge: f32 = 0,
    bank_deposits: ?Record = null,
    flanking: ?Record = null,
    camo: ?Record = null,
    beams: ?Record = null,
    streams: ?Record = null,
    team: ?@import("../catalog/types/knowledge.zig").Spec = null,
    sale_bonuses: std.StringHashMapUnmanaged(f32) = .empty,
    prep: Node = .{},
    restrictions: Node,
    free: Node,
    discounts: Node,
    upgrades: std.ArrayList(Record) = .empty,
    tower_mods: std.ArrayList(modifiers.Binding) = .empty,

    pub fn load(a: Allocator, g: *const graph.Graph, r: *rules.Rules, names: []const Text, hero: ?Text) !Selection {
        const list = if (names.len == 1 and eq(names[0], "all")) blk: {
            var all: std.ArrayList(Text) = .empty;
            var it = try g.root().children("allKnowledge");
            while (try it.next()) |choice| try all.append(a, choice.name());
            break :blk all.items;
        } else try a.dupe(Text, names);
        std.mem.sortUnstable(Text, list, {}, less);
        var s = Selection{ .source = g, .names = list, .restrictions = out.array(a), .free = out.object(), .discounts = out.array(a) };
        if (list.len == 0) return s;
        if (eq(r.mode, "Clicks")) return error.KnowledgeDisabled;
        const choices = try graph.Index.init(a, g, "allKnowledge");
        for (list, 0..) |name, i| {
            if (i > 0 and eq(list[i - 1], name)) return error.DuplicateKnowledge;
            const choice = try choices.get(name);
            const mod = try choice.child("mod") orelse return error.MissingKnowledgeModel;
            var it = try mod.children("mutatorMods");
            while (try it.next()) |m| try s.apply(a, r, name, m, hero);
        }
        try s.powers.prep(a, &s.prep);
        s.source = try modifiers.apply(a, g, s.tower_mods.items, s.beams);
        return s;
    }

    fn apply(s: *Selection, a: Allocator, r: *rules.Rules, name: Text, m: Record, hero: ?Text) !void {
        if (std.meta.stringToEnum(modifiers.Kind, m.kind())) |kind| return s.tower_mods.append(a, .{ .name = name, .mod = m, .kind = kind });
        if (m.is("StartingCashModModel")) {
            r.startingCash(try m.number("changeBase"), try m.number("addition"), try m.number("multiplier"));
        } else if (m.any(&.{ "ComortaratedStrikeModModel", "EmergencyUnlockModModel" })) {
            // The paired AddAbilityToTower model carries the settings. The
            // simulation-level instance coordinates targets across the team.
            return;
        } else if (m.is("CrossTheStreamsModModel")) {
            s.streams = m;
        } else if (m.is("StartingShieldModModel")) {
            if (!eq(r.mode, "Impoppable")) {
                s.shield = try m.number("startingShield");
                s.max_shield = try m.number("maxShield");
                s.recharge = try m.number("shieldPerRound");
            }
        } else if (m.is("PreGamePrepModModel")) {
            const p = try m.child("projectileModel") orelse return error.MissingPrep;
            const damage = try p.behavior("DamageModel") orelse return error.MissingPrep;
            s.prep = try out.node(a, .{ .fromExit = m.value("distFromEdgeOfMap"), .radius = p.value("radius"), .pierce = @as(i32, @intFromFloat(try p.number("pierce"))), .damage = @as(i32, @intFromFloat(try damage.number("damage"))), .immune = damage.value("immuneBloonProperties") });
            if (try p.behavior("ClearHitBloonsModel")) |clear| {
                try out.put(a, &s.prep, "clearHits", try clear.frames("interval"));
            }
        } else if (m.is("TierFiveCountModModel")) {
            try out.add(a, &s.restrictions, .{ .towerBaseId = m.value("towerBaseId"), .path = m.value("path"), .tier = m.value("tier"), .maxCountModifier = m.value("maxCountAdditive") });
        } else if (m.is("FreeTowerModModel")) {
            try out.put(a, &s.free, try m.text("baseTowerID"), .{ .charges = m.value("charges"), .exclusive = m.value("mutuallyExclusiveWith") });
        } else if (m.is("SimTowerDiscountModModel")) {
            const towers = if (try m.flag("useAllHeroes")) try a.dupe(Text, &.{hero orelse return}) else try csv(a, try m.text("tower"));
            try out.add(a, &s.discounts, .{ .towers = towers, .multiplier = m.value("multiplier"), .subtraction = m.value("subtraction"), .charges = m.value("charges") });
        } else if (m.is("TowerSellModModel") and try m.number("additional") == 0) {
            try s.sale_bonuses.put(a, name, try m.number("mutltiplier"));
        } else if (m.is("UpgradeCostModModel")) {
            try s.upgrades.append(a, m);
        } else if (m.is("GrantCamoDetectForAbilityModModel") and m.truth("useAbilityDuration")) {
            s.camo = m;
        } else if (m.is("AddSimBehaviorToSimModModel") and try m.find("models", "AddProjectileBehaviorToTowerWithFiltersModel") != null) {
            s.beams = try m.only("models") orelse return error.InvalidTeamRule;
        } else if (m.is("WeaponReloadPercentageOnTargetPrioModModel")) {
            if (!m.value("targetType").is("Last")) return error.InvalidTeamRule;
            s.flanking = m;
        } else if (try @import("team.zig").apply(&s.team, m)) {
            return;
        } else if (m.is("BankDepositsModModel")) {
            s.bank_deposits = m;
        } else if (m.is("BloonHealthModModel")) {
            r.sabotage = try m.number("percentageHealthReduced");
        } else if (s.air.apply(m) or try s.hero.apply(a, m) or try s.powers.apply(a, m)) {
            return;
        } else if (!m.any(&.{ "AddBuffIconModModel", "ShowSunTempleSacrificeStatsModModel", "ShowParagonDegreePredictionModModel", "OnMonkeyKnowledgePurchaseModModel", "MonkeyMoneyModModel" })) {
            std.log.err("Missing knowledge behavior {s} ({s})", .{ name, m.kind() });
            return error.UnsupportedKnowledge;
        }
    }

    pub fn targets(tower: Record, mod: ?Record) !bool {
        const rule = mod orelse return false;
        var it = try tower.children("mods");
        while (try it.next()) |edge| if (edge.value("mod").is(rule.name())) return true;
        return false;
    }

    // TowerSell.TransformSalePerc (10e46b0) contributes to the tower's
    // resale percentage alongside sellbackModifierAdd.
    pub fn applySale(s: *const Selection, a: Allocator, tower: Record, commerce: *Node) !void {
        if (s.sale_bonuses.count() == 0) return;
        var it = try tower.children("mods");
        var bonus: f32 = 0;
        while (try it.next()) |edge| bonus += s.sale_bonuses.get(try edge.text("mod")) orelse 0;
        if (bonus != 0) try out.put(a, commerce, "sell", try commerce.value(f32, "sell", 0) + bonus);
    }

    pub fn upgradeCost(s: *const Selection, name: Text, initial: i32) !i32 {
        var price = initial;
        for (s.upgrades.items) |m| {
            if (!m.value("upgradeName").is(name)) continue;
            const fraction = @as(f32, @floatFromInt(price)) * try m.number("percentageReduced");
            price -= @as(i32, @intFromFloat(fraction)) + try m.int("amountReduced");
        }
        return price;
    }

    pub fn cost(s: *const Selection, name: Text, raw: f32) !i32 {
        if (try s.free.get(name).value(u32, "charges", 0) != 0) return 0;
        var discount: f32 = 0;
        var flat: f32 = 0;
        for (try s.discounts.list()) |row| {
            if (try row.read(i32, "charges") != 0 and try row.get("towers").hasString(name)) {
                discount += try row.read(f32, "multiplier");
                flat += try row.read(f32, "subtraction");
            }
        }
        return rules.shopPrice((raw - flat) * (1 - discount));
    }
};
