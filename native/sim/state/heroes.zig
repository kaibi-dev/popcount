pub const Benjamin = struct {
    const Syphon = @import("../../catalog/types/heroes.zig").Benjamin.Syphon;

    pub const Entry = struct {
        owner: i64,
        skim: f32,
        until: u32 = 0,
        rule: ?Syphon = null,
    };
};

pub const Hex = struct {
    pub const Jump = struct { slot: u32, spec: u32, frames: u32 };
};

pub const Vigilante = struct {
    const Spec = @import("../../catalog/types/heroes.zig").Vigilante.Spec;

    pub const State = struct {
        last: ?u32 = null,
        expires: u32 = 0,

        // OnLivesLost (10eb7a0). The two time windows are inclusive.
        pub fn trigger(s: *State, now: u32, spec: *const Spec, bonus: f32) bool {
            if (s.last) |at| {
                const frames: f32 = @floatFromInt(spec.cooldown);
                const speed = @max(0.01, 1 + spec.scale + bonus);
                const delay: u32 = @intFromFloat(@min(1.0e9, (1 / speed) * frames * 0.016666668 * 60));
                if (now -| at <= spec.duration +| delay) return false;
            }
            s.last = now;
            s.expires = now +| spec.duration +| 1;
            return true;
        }
    };

    pub const Entry = struct {
        slot: u32,
        spec: *const Spec,
        state: State,
        bonus: f32,
    };
};
