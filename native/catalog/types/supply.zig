const track = @import("../../core/track.zig");
const Vec = track.Vec;
const model = @import("../model.zig");
const std = @import("std");

pub const Pointer = struct {
    point: ?Vec = null,
    angle: f32 = 0,
    velocity: f32 = 0,

    pub fn wrap(angle: f32) f32 {
        const v = @rem(angle, 360);
        return if (v > 180) v - 360 else if (v < -180) v + 360 else v;
    }
};

pub const Rules = struct {
    offset: f32,
    active: bool,
    closest: bool,
    select: bool,
    point_only: bool,
    fallback: bool,

    pub fn targeting(self: Rules, mode: model.Target) model.Target {
        // A point supplier may coexist with explicit track priorities.
        // Only attacks without their own track mode need the default.
        return switch (mode) {
            .SmartTrack, .AutoTrack, .CloseTrack, .TargetSelectedPoint, .Track => mode,
            else => if (self.point_only) .TargetSelectedPoint else if (self.closest) .CloseTrack else .Track,
        };
    }

    pub fn enabled(self: Rules, mode: model.Target) bool {
        return !self.select or self.point_only or mode == .TargetSelectedPoint;
    }
};

pub const Spot = struct {
    path: u32,
    center: f32,
    pos: Vec,
    height: f32,
};

pub const Spots = std.ArrayList(Spot);

pub const State = struct {
    reach: f32 = 0,
    order: ?[]const u32 = null,
    next: u32 = 0,
    lane: u32 = 0,
};
