const model = @import("../model.zig");

pub const Barrier = struct {
    attack: u32,
    offset: f32,
    chance: f32,
    duration: u32,
    reduction: f32,
    cancel: u32,
    filter: model.Filter,

    pub fn valid(q: Barrier, count: usize) bool {
        return q.attack < count and q.duration > 0 and q.chance >= 0 and q.chance <= 1 and q.reduction >= 0 and q.reduction <= 1;
    }
};

pub const Heal = struct { interval: u32, amount: f32, cap: f32 };
