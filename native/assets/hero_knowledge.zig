//! Hero knowledge from the selected GameModel records. Keep paid-level
//! pricing, placement experience and round awards independent.
const std = @import("std");
const Record = @import("graph.zig").Record;
const out = @import("output.zig");

pub const Selection = struct {
    cost: f32 = 1,
    cost_mod: ?[]const u8 = null,
    bonus: f32 = 0,
    transforms: std.ArrayList(Record) = .empty,
    levels: u32 = 0,

    pub fn apply(s: *Selection, a: std.mem.Allocator, m: Record) !bool {
        if (m.is("HeroCostToLevelModModel")) {
            s.cost_mod = m.name();
            s.cost *= try m.number("costMultiplier");
        } else if (m.is("TowerXpModModel")) {
            try s.transforms.append(a, m);
        } else if (m.is("HeroXPBonusModModel")) {
            s.bonus += try m.number("percentMultiplier");
        } else if (m.is("HeroXpInjectionModModel")) {
            const levels = try m.int("levels");
            if (levels < 0 or levels > 19 or try m.int("amount") != 0 or try m.flag("subtractHeroCost")) return error.UnsupportedHeroInjection;
            s.levels += @intCast(levels);
        } else return false;
        return true;
    }

    // HeroCostToLevelModModel.Mutate (15f6d00) multiplies the matching
    // HeroModel's costPerXpToLevel, independently of placement cost.
    fn price(s: Selection, tower: Record, hero: Record) !f32 {
        const raw = try hero.number("costPerXpToLevel");
        const name = s.cost_mod orelse return raw;
        var it = try tower.children("mods");
        while (try it.next()) |edge| {
            if (!edge.value("mod").is(name)) continue;
            const targets = try edge.text("target");
            if (targets.len == 0) return raw * s.cost;
            var parts = std.mem.tokenizeScalar(u8, targets, ',');
            while (parts.next()) |part| if (std.mem.eql(u8, hero.name(), std.mem.trim(u8, part, " "))) return raw * s.cost;
        }
        return raw;
    }

    pub fn describe(s: Selection, a: std.mem.Allocator, tower: Record, model: Record, next: @import("graph.zig").Value) !out.Node {
        var row = try out.node(a, .{
            .level = tower.value("tier"),
            .scale = model.value("xpScale"),
            .price = try s.price(tower, model),
            .next = next,
        });
        // The other two mutators add simulation behaviors (13e5df0 and
        // 15f7040). The selected hero carries their parameters into a match.
        if (s.bonus != 0) try out.put(a, &row, "bonus", s.bonus);
        if (s.levels != 0 and (try tower.int("tier")) == 1) try out.put(a, &row, "levels", s.levels);
        // TowerXpModModel.Mutate (1607db0) appends a TransformTowerXp
        // behavior per matching tower edge. Keep the model order, which is
        // independent of the user's knowledge selection order.
        if (s.transforms.items.len > 0) {
            var transforms = out.array(a);
            var it = try tower.children("mods");
            while (try it.next()) |edge| for (s.transforms.items) |mod| {
                if (edge.value("mod").is(mod.name())) try out.add(a, &transforms, try mod.number("multiplier"));
            };
            if (transforms.nonempty()) try out.put(a, &row, "transforms", transforms);
        }
        return row;
    }
};
