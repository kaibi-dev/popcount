//! Decode the simulation-level knowledge models independently from ordinary
//! tower mutations. Their values must survive assembly for later team changes.
const Record = @import("graph.zig").Record;
const Spec = @import("../catalog/types/knowledge.zig").Spec;
const src = @import("source.zig");

fn uint(q: Record, key: src.Text) !u32 {
    const n = try q.int(key);
    if (n < 0) return error.InvalidKnowledgeValue;
    return @intCast(n);
}

fn filter(model: Record, class: src.Text) !Record {
    var it = try model.children("towerFilters");
    while (try it.next()) |f| if (f.is(class)) return f;
    return error.MissingTowerFilter;
}

fn behavior(s: *Spec, m: Record) !void {
    if (m.is("RateMultiplierPerTowerModel")) {
        if (!m.truth("disableOnDuplicate") or !m.truth("countUnique")) return error.InvalidTeamRule;
        s.unique_bonus = try m.number("rateMultiplierBonus");
        s.unique_cap = try uint(m, "towerBonusCap");
    } else if (m.is("TheEarlyBirdModel")) {
        s.bird = .{
            .tower = try m.text("towerBaseId"),
            .path = try uint(m, "towerPath"),
            .tier = try uint(m, "pathTier"),
            .discount = try m.number("discountAdditive"),
            .charges = try uint(m, "totalCharges"),
        };
    } else if (m.is("PhilosoraptorSimulationBehaviorModel")) {
        if (!m.value("petTowerIdToMutate").is("Microraptor")) return error.InvalidTeamRule;
        s.raptor_rate = try m.number("rateMultiplierPerCharge");
        s.raptor_max = try uint(m, "maxRateCharges");
    } else if (m.is("AddBehaviorToTowerWithFiltersModel")) {
        const group = try filter(m, "FilterInBaseTowerIdModel");
        const ids = try group.values("baseIds");
        if (ids.len != 1) return error.InvalidTeamRule;
        var it = try m.children("towerBehaviors");
        while (try it.next()) |b| {
            if (b.is("IncreaseTowersFireRateBehaviorModel") or b.is("IncreaseTowersPierceBehaviorModel")) {
                const lone = try filter(m, "FilterInLoneTowerModel");
                if (!ids[0].is("MortarMonkey") or !lone.truth("excludeHeroes")) return error.InvalidTeamRule;
                if (b.has("fireRateMultiplier")) {
                    s.mortar_rate = try b.number("fireRateMultiplier");
                } else s.mortar_pierce = try b.number("pierceMultiplier");
            } else if (b.is("EmissionArcCountBuffModel")) {
                const f = try filter(m, "FilterInTowerHighestTierFirstModel");
                if (!ids[0].is("NinjaMonkey") or try f.int("tierPath") != 0 or !f.truth("includeParagon")) return error.InvalidTeamRule;
                s.ninja_tier = try uint(f, "minTier");
                s.ninja_count = try uint(b, "additionalCount");
            } else if (!ids[0].is("Mermonkey")) {
                return error.InvalidTeamRule;
            } else if (b.is("PiercePercentageSupportModel")) {
                const f = try filter(m, "FilterInTowerTiersModel");
                const tier = try uint(f, "path1MinTier");
                if (tier >= s.coral.len or tier != try uint(f, "path1MaxTier")) return error.InvalidTeamRule;
                s.coral[tier] = try b.number("percentIncrease");
            } else if (b.is("SupportStackingProjectileSizeModel")) {
                const f = try filter(m, "FilterInTowerTiersModel");
                s.splash_tier = try uint(f, "path3MinTier");
                s.splash_limit = try uint(b, "maxStacks");
                s.splash = try b.number("sizeMultiplier");
            } else if (b.is("TheOceansChosenBehaviorModel")) {
                const f = try filter(m, "FilterInTowerByCountModel");
                s.ocean_limit = try uint(f, "towerLimit");
                s.ocean_discount = try b.number("upgradeDiscountMultiplier");
                s.ocean_freeze = try b.number("freezeDurationMultiplier");
            } else return error.UnknownTeamBehavior;
        }
    } else return error.UnknownTeamBehavior;
}

pub fn apply(team: *?Spec, m: Record) !bool {
    var spec = team.* orelse Spec{};
    if (m.is("ComeOnEverybodyModModel")) {
        spec.primary_rate = try m.number("rateMultiplier");
        spec.primary_discount = try m.number("discountMultiplier");
    } else if (m.is("ParagonOfPowerModModel")) {
        spec.paragon_rate = try m.number("rateMultiplier");
    } else if (m.is("AddSimBehaviorToSimModModel")) {
        var it = try m.children("models");
        while (try it.next()) |q| try behavior(&spec, q);
    } else return false;
    team.* = spec;
    return true;
}
