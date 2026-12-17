//! Ezili's Hex follows the source weapon through a rebind. On degradation
//! the engine pays out the child tree without instantiating any children.
const std = @import("std");
const status = @import("../../bloons/status.zig");
const World = @import("../../sim/world.zig").World;
const bloon = @import("../../bloons/bloon.zig");
const Layer = @import("../../catalog/model.zig").Layer;

pub const Jump = struct { slot: u32, spec: u32, frames: u32 };

// Hex.Process (1353270) truncates the product before adding one.
pub fn points(layer: Layer, fraction: f32) u32 {
    if (!layer.moab) return 0;
    const scaled = @as(f32, @floatFromInt(layer.hp)) * fraction;
    return @as(u32, @intFromFloat(@min(2147483520, scaled))) + 1;
}

// Hex.ModifyDamageResult (1352e70) and PostDegrade (1352fb0).
// The direct hit keeps its owner. Ezili receives credit for the saved leak.
pub fn pop(w: *World, b: *const bloon.Bloon, layer: Layer) !bool {
    if (!layer.moab) return false;
    for (b.effects) |e| {
        const spec = w.data.effects[e.spec];
        if (spec.hex == 0) continue;
        const saved = @max(0, layer.leak - @as(f32, @floatFromInt(layer.hp)));
        w.cycles[e.weapon].damage += @intFromFloat(saved);
        // HexManager.FindNewTarget (105b150) uses whole seconds and
        // declines jumps with less than two seconds left.
        const frames = (e.expires -| w.clock) / 60 * 60;
        if (frames >= 120 and !w.data.weapons[e.weapon].sold) {
            try w.hexes.append(w.alloc, .{ .slot = e.weapon, .spec = e.spec, .frames = frames });
        }
        return true;
    }
    return false;
}

pub fn advance(w: *World) !void {
    for (w.hexes.items) |j| {
        const source = w.data.weapons[j.slot];
        if (source.sold) continue;
        const target = bloon.select(w, source, w.attack(source.attack), null, null) orelse continue;
        const b = &w.bloons.items[w.indexOf(target.id) orelse continue];
        try status.attachFor(w, b, j.spec, j.slot, j.frames);
    }
    w.hexes.clearRetainingCapacity();
}
