const model = @import("../model.zig");
const Vec = @import("../../core/track.zig").Vec;

pub const Area = struct { radius: f32, on_screen: bool, effect: u32 };

pub const Rupture = struct { attack: u32, interval: u32 };

pub const Explosion = struct { spec: Rupture, current: usize, end: usize, wait: u32 = 0 };

pub const Setup = struct {
    slot: u32,
    limit: f32,
    growth: f32,
    step: f32,
    rings: []const []const Vec,
    areas: []const Area,
    initial: State,

    pub fn validate(self: Setup, data: *const model.Inputs) !void {
        if (self.slot >= data.firing or self.step <= 0 or self.limit <= 0 or self.growth < 0 or
            self.initial.ring > self.rings.len) return error.InvalidForest;
        for (self.areas) |area| if (area.effect >= data.effects.len) return error.InvalidForest;
    }
};

pub const State = struct {
    radius: f32,
    generated: f32,
    ring: usize,
    explosion: ?Explosion = null,
    paused: u32 = 0,
};

pub const Config = struct {
    limit: f32,
    growth: f32,
    step: f32,
    offset: f32,
    areas: []const Area,

    pub fn validate(c: Config, effects: usize, weapons: usize) !void {
        if ((c.areas.len != 3 and c.areas.len != 1) or weapons == 0 or c.limit <= 0 or c.growth < 0 or c.step <= 0 or c.limit / c.step > 65535) return error.InvalidForest;
        for (c.areas) |area| if (area.effect >= effects) return error.InvalidForest;
    }
};
