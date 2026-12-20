//! VigilanteTowerBehavior. Loss and cash events are separate. A first leak
//! turns the buff on before cash is awarded, but after lives are deducted.
const std = @import("std");
const Match = @import("../../sim/match.zig").Match;
const World = @import("../../sim/world.zig").World;
const Layer = @import("../../catalog/model.zig").Layer;
const Bloon = @import("../../bloons/bloon.zig").Bloon;
pub const Spec = @import("../../catalog/types/heroes.zig").Vigilante.Spec;
pub const State = @import("../../sim/state/heroes.zig").Vigilante.State;
pub const Entry = @import("../../sim/state/heroes.zig").Vigilante.Entry;

pub fn bind(w: *World, m: *const Match) !void {
    var entries: std.ArrayList(Entry) = .empty;
    for (m.towers.items) |*t| {
        const spec = if (m.profile(t).vigilante) |*s| s else continue;
        const slot = @import("../abilities/casting.zig").primary(w.data.weapons[0..w.data.firing], t.id) orelse continue;
        try entries.append(w.alloc, .{ .slot = slot, .spec = spec, .state = t.vigilante, .bonus = t.cooldown });
    }
    w.vigilantes = entries.items;
}

pub fn damage(w: *const World, layer: *const Layer) f32 {
    if (layer.leak > 1 and !layer.vigilante_exempt) for (w.vigilantes) |v| {
        if (w.clock >= v.state.expires) continue;
        if (v.spec.highest) |cap| if (layer.number <= cap) return 1;
    };
    return layer.leak;
}

// OnBloonLeaked (10eb180). Each leak pays once across all participating
// towers. Regrown layers above the original low water mark do not pay.
pub fn lost(w: *World, b: *const Bloon) void {
    var layer = &w.data.layers[b.layer];
    var paid = layer.vigilante_exempt or b.unpaid;
    var restored = b.restored;
    while (restored != 0 and layer.children.len != 0) : (restored -= 1) {
        layer = &w.data.layers[layer.children[0]];
    }
    for (w.vigilantes) |*v| {
        if (v.state.trigger(w.clock, v.spec, v.bonus)) w.rebind = true;
        if (w.primordial != null or paid or w.clock >= v.state.expires or v.spec.value == 0 or layer.number == 0) continue;
        const income = w.waveIncome(b.wave) orelse w.data.pop_income;
        const amount = income * layer.total_cash * v.spec.value * w.data.economy.multiplier;
        w.economy.receive(w, amount);
        w.cycles[v.slot].earned += amount;
        paid = true;
    }
}
