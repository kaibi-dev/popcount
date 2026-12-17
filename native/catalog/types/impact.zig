const model = @import("../model.zig");

pub const Cost = struct { tags: u64, amount: u32, exhaust: bool };

pub const Refund = struct { names: []const []const u8, threshold: f32, amount: u32 };

pub const Cash = struct { threshold: f64, modifiers: []const model.Modifier };

pub const Health = struct { percent: f32, tags: u64, spawn_only: bool };

pub const Cleanse = struct {
    layers: []const u32,
    damage: bool,
    exclude: u64,
    require: u64,
    lead: u64,
    pop: u32 = model.none,
};

pub const Scale = struct { tag: u64, factor: f32 };

pub const Push = struct { distance: f32, tag: u64, damage: bool, scales: []const Scale };

pub const Wind = struct {
    low: f32,
    high: f32,
    chance: f32,
    speed: f32,
    constant: f32,
    scale: f32,
    tags: u64,
    moab: bool,
    match: u64,
    inclusive: bool,
};
