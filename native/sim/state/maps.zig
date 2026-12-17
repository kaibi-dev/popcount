pub const Actor = struct {
    const Spec = @import("../../catalog/types/map_features.zig").Actor.Spec;
    const Vec = @import("../../core/track.zig").Vec;
    const model = @import("../../catalog/model.zig");

    pub const State = struct {
        spec: *const Spec,
        owner: i64,
        slot: u32 = model.none,
        angle: f32,
        fire: u32 = 0,
        hook: u32 = 0,
        level: usize = 0,
        active: u32 = model.none,
        velocity: f32 = 0,
        accelerating: bool = false,
        orbit: f32 = 0,
        returning: ?Vec = null,
        search: u32 = 0,
    };
};

pub const Fire = struct {
    const Vec = @import("../../core/track.zig").Vec;

    pub const Counter = struct {
        event: u32,
        pos: Vec,
        radius2: f32,
        threshold: u32,
        cooldown: u32,
        after: u32,
        active: bool,
        count: u32 = 0,
        triggered: bool = false,
    };
};

pub const Towers = struct {
    const track = @import("../../core/track.zig");
    const Chip = @import("../../catalog/types/map_features.zig").Towers.Chip;
    const none = @import("../../catalog/model.zig").none;
    const actor = Actor;
    const Vec = track.Vec;

    pub const State = struct {
        due: u32 = none,
        placed: bool = false,
        position: Vec = .{},
        hits: u32 = 0,
        chip: ?Chip = null,
        pending: bool = false,
        graves: u8 = 0,
        device: ?actor.State = null,
    };
};
