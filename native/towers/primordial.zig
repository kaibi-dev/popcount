//! Root of All Nature. The aura is attached to the owning Paragon.
//! Both the charge timer and the active mutator survive a round boundary.
const std = @import("std");
const World = @import("../sim/world.zig").World;
pub const Spec = @import("../catalog/types/abilities.zig").Primordial.Spec;

pub const State = struct {
    owner: i64,
    timer: u8 = 0,
    spec: Spec,

    // PrimordialWrath.Process (1183d20) tests current cash on every
    // active frame, and bills only when the incremented timer exceeds 60.
    pub fn advance(s: *State, w: *World) bool {
        if (w.cash < s.spec.minimum) return false;
        s.timer += 1;
        if (s.timer > 60) {
            const cash: f32 = @floatCast(w.cash);
            w.cash -= std.math.clamp(cash * s.spec.fraction, s.spec.minimum, s.spec.maximum);
            s.timer = 0;
        }
        return true;
    }
};
