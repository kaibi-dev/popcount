const track = @import("../../core/track.zig");
const Vec = track.Vec;

pub const Capture = struct { ignore: u64, storage: bool, per_layer: u32, on_damage: bool };

pub const Scrap = struct {
    kill: f32,
    exclude: u64,
    threshold: f32,
    radius: f32,
    damage: f32,
    preload: f32,
};

pub const Held = struct {
    id: u32,
    started: ?u32 = null,
    hits: u32 = 0,
    damage: f32 = 0,
    elapsed: u32 = 0,
};

pub const Snapshot = struct {
    queue: []const Held,
    direction: Vec,
    scrap: f32,
    deposited: f32 = 0,
};

pub const Setup = struct {
    hit: u32,
    interval: u32,
    offset: [3]f32,
    speed: f32,
    capacity: u32,
    limit: u32,
    hits: u32,
    moab_limit: u32,
    blocks: bool,
    damage_cap: f32,
    displacement: f32,
    storage: bool,
    max_scrap: f32,
    decay: f32,
    deposit: f32 = 0,
    per_deposit: f32 = 0,
    conversion: f32,
    cash_multiplier: f32,
    round_end: bool,
    wind: struct { low: f32, high: f32, speed: f32, tags: u64, scale: f32 },
    initial: Snapshot,
    weapon: u32,
};
