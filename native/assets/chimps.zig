//! Build 58.2 ChimpsModModel.Mutate (147c990). Modify the scenario view
//! before projection so ability visibility and cash multipliers agree.
const std = @import("std");
const graph = @import("graph.zig");
const Editor = @import("patch.zig").Editor;
const Record = graph.Record;
const Text = []const u8;

// AbilityModel.IsHiddenWhenNoIncome (15b9fb0), type sets from 15ba390.
// Keep mixed abilities that still provide damage, slowing or a wall.
fn hidden(e: *Editor, ability: Record) !bool {
    var income = false;
    for (try e.descendants(ability)) |link| {
        if (link.record.any(&.{ "DamageModel", "WallOfTreesModel", "SlowModel" })) return false;
        if (link.record.any(&.{ "CashModel", "CashPerTowerInRangeModel", "ImfLoanModel" })) income = true;
    }
    return income;
}

const Change = struct { kind: Text, zero: []const Text = &.{}, one: ?Text = null };
const changes = [_]Change{
    .{ .kind = "PerRoundCashBonusTowerModel", .zero = &.{ "cashPerRound", "cashRoundBonusMultiplier" } },
    .{ .kind = "TradeEmpireBuffModel", .zero = &.{"cashPerRoundPerMechantship"} },
    .{ .kind = "CashModel", .zero = &.{ "minimum", "maximum", "emittedByCashEarnedMultiplier" } },
    .{ .kind = "DepletionToCashModel", .zero = &.{ "minimum", "maximum" } },
    .{ .kind = "SkimBloonsModel", .zero = &.{"skimAmount"} },
    .{ .kind = "ImfLoanModel", .zero = &.{ "amount", "incomeRecoveryRate" } },
    .{ .kind = "CashIncreaseModel", .zero = &.{ "increase", "multiplier" } },
    .{ .kind = "IncreaseBloonWorthModel", .zero = &.{"cash"}, .one = "cashMultiplier" },
    .{ .kind = "IncreaseBloonWorthWithTierModel", .zero = &.{"cashPerTier"} },
    .{ .kind = "MonkeyopolisModel", .zero = &.{"cashFromCrate"} },
    .{ .kind = "EatBloonModel", .one = "rbeCashMultiplier" },
    .{ .kind = "WallOfTreesModel", .one = "rbeCashMultiplier" },
    .{ .kind = "SyphonModel", .one = "multiplier" },
    .{ .kind = "MonkeyCityIncomeSupportModel", .zero = &.{"incomeModifier"} },
    .{ .kind = "BonusCashZoneModel", .one = "multiplier" },
    .{ .kind = "VigilanteTowerBehaviorModel", .zero = &.{"bloonLeakValueModifier"} },
    .{ .kind = "BloonscrapperModel", .zero = &.{"cashMultiplier"} },
    .{ .kind = "GiveCashOnPopModel", .zero = &.{ "flatCashAmount", "cashMultiplier" } },
};

pub fn apply(a: std.mem.Allocator, g: *const graph.Graph) !*const graph.Graph {
    var e = try Editor.init(a, g);
    // Records can be shared across upgrades. Apply each mutation once.
    // The reader groups records by class. Resolve the mutation once per
    // run, including the many classes that need no changes.
    var previous: ?*const graph.Class = null;
    var change: ?Change = null;
    for (g.nodes, 0..) |slot, id| {
        if (slot.kind != .record) continue;
        if (slot.class != previous) {
            previous = slot.class;
            const kind = slot.class.?.name;
            change = for (changes) |candidate| {
                if (std.mem.eql(u8, kind, candidate.kind)) break candidate;
            } else null;
        }
        const r = try e.view.record(@intCast(id));
        if (r.is("AbilityModel")) {
            if (try hidden(&e, r)) try e.set(r, "isHidden", .{ .boolean = true });
            continue;
        }
        if (r.is("CashPerTowerInRangeModel")) {
            // ChimpsModModel.Mutate (147ce75) replaces the whole table.
            try e.number(r, "baseCash", 0);
            const zero: [6]graph.Value = @splat(.{ .float = 0 });
            try e.set(r, "extraCashPerTier", try e.array(&zero, false));
            continue;
        }
        if (change) |mutation| {
            for (mutation.zero) |field| try e.number(r, field, 0);
            if (mutation.one) |field| try e.number(r, field, 1);
        }
    }
    return e.view;
}
