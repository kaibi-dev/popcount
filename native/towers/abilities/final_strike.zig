//! FinalStrike.UpdateMissileLaunching (1166060). Round time stops between waves.
//! The three launches retry on the same priority until there is a valid target.
const World = @import("../../sim/world.zig").World;
const Bloon = @import("../../bloons/bloon.zig").Bloon;
const Vec = @import("../../core/track.zig").Vec;
const model = @import("../../catalog/model.zig");

pub const Spec = @import("../../catalog/types/abilities.zig").FinalStrike.Spec;
pub const Countdown = @import("../../sim/state/abilities.zig").FinalStrike.Countdown;

// Strong uses PercThroughMap to break ties (fedc00, fedc30). First
// uses distance left to leak. Close measures from the submarine.
fn target(c: Countdown, w: *const World, pos: Vec) ?*const Bloon {
    var result: ?*const Bloon = null;
    var best: f32 = -1;
    var secondary: f32 = 0;
    for (w.bloons.items) |*b| {
        const layer = w.data.layers[b.layer];
        const valid = model.Filter{ .on_screen = false };
        if (b.hp == 0 or b.invulnerable or !@import("../../combat/eval.zig").allows(valid, layer, b, w)) continue;
        const path = w.data.paths[b.path];
        const danger = if (c.fired == 0) layer.danger else 0;
        const distance = switch (c.fired) {
            0 => -b.distance / path.length,
            1 => path.remaining(b.distance),
            else => @import("../../bloons/geometry.zig").center(b, w).sub(pos).len2(),
        };
        if (result != null and (danger < best or (danger == best and distance >= secondary))) continue;
        result = b;
        best = danger;
        secondary = distance;
    }
    return result;
}

pub fn advance(c: *Countdown, w: *World) !bool {
    const launcher = w.data.weapons[c.slot];
    if (w.clock < launcher.muted_until) {
        c.due +|= 1;
        return false;
    }
    if (w.clock < c.due) return false;
    const b = target(c.*, w, launcher.pos) orelse return false;
    try @import("../frost.zig").emit(w, c.slot, c.spec.attack, b.pos, @import("../../bloons/geometry.zig").height(b, w));
    w.fire_count += 1;
    c.fired += 1;
    c.due = w.clock +| c.spec.interval;
    return c.fired == 3;
}
