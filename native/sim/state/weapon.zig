const track = @import("../../core/track.zig");
const Signal = @import("../../catalog/types/projectiles.zig").Weapon.Signal;
const Vec = track.Vec;
const EmissionTarget = @import("../../catalog/types/flight.zig").EmissionTarget;
const bloon = @import("../../catalog/types/bloon.zig");
const model = @import("../../catalog/model.zig");

pub const Fire = struct { companion: u32 = model.none, owner: i64 = 0, attack: u32 = model.none, rate: u32, offset: i32, last: i64, started: i32 = -1 };

pub const Plane = struct {
    pub const base = 0x400000000;
    key: i64,
    parent: i64,
    name: []const u8,
    pos: Vec,
    born: u32,
    range: f32,
    reset: bool,
    damage: u64 = 0,
    pops: u64 = 0,
};

pub const Cycle = struct {
    // Recomputed after restoring the cycle on each binding.
    ordinary: bool = false,
    plane: ?*Plane = null,
    sentry: u32 = model.none,
    sentry_rotation: f32 = 0,
    child: enum { absent, paused, ready } = .absent,
    shove_due: u32 = 0,
    bonus: @import("abilities.zig").Heat.Counter = .{},
    orbit: Vec = .{ .y = 1 },
    blades: @import("../../towers/orbit.zig").State = .{},
    spent_ammo: u32 = 0,
    zap: @import("towers.zig").Sky.Chain = .{},
    pierce_until: u32 = 0,
    jet_count: [2]u32 = .{ 0, 0 },
    winter_count: u32 = 0,
    winter_tier: f32 = 0,
    winter_in_zone: u32 = 0,
    winter_until: [8]u32 = @splat(0),
    bird: ?@import("../../catalog/types/companions.zig").Falcon.State = null,
    latch: ?struct { id: u32, pos: Vec, height: f32, offset: Vec, rotation: f32 } = null,
    drag_height: f32 = 0,
    drag: ?@import("../../catalog/types/companions.zig").Shark.Drag = null,
    limited_until: u32 = 0,
    next_site: u32 = 0,
    heading: f32 = 0,
    preemptive_right: bool = false,
    chassis: ?struct { height: f32 = 0, angle: f32 = 0, offset: f32 = 0, target: ?f32 = null, paused: ?u32 = null } = null,
    tracked: ?struct { id: u32, offset: Vec } = null,
    spin: f32 = 0,
    psi_ready: u32 = 0,
    ready: u32,
    last_emission: i64 = 0,
    last_period: u32 = 0,
    initialized: bool = false,
    volley: u32,
    fraction: f32 = 0,
    clip: u32 = 0,
    pending: ?bloon.Aim = null,
    pending_target: EmissionTarget = .{},
    pending_camo: bool = false,
    camo_clone: bool = false,
    last_bloon_pos: Vec = .{},
    due: u32 = 0,
    companion: struct { damage: u64 = 0, pops: u64 = 0, born: ?u32 = null } = .{},
    damage: u64 = 0,
    pops: u64 = 0,
    earned: f64 = 0,
    timing: @import("../../catalog/types/timing.zig").State = .{},
    dispenser: @import("../../catalog/types/supply.zig").State = .{},
    supply_mask: u8 = 0,
    beam: @import("../../catalog/types/projectiles.zig").Beam.State = .{},
    last_point: ?bloon.Point = null,
    signal: ?Signal = null,
    delayed: ?@import("../../catalog/types/air.zig").Burst = null,
    initialized_emissions: u4 = 0,
    checked: ?u32 = null,
    visible: bool = false,
    had_valid_target: bool = false,

    // last_period is nonzero only for a simple reload with a known origin.
    pub fn readyAtRate(self: *const Cycle, period: u32) u32 {
        if (self.last_period == 0 or self.ready < self.last_period) return self.ready;
        return self.ready - self.last_period +| period;
    }
};
