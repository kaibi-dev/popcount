//! Shared targeting commands. Each Dartling stores its own previous target
//! independently of the shorter ability cooldown and timed swivel grant.
const std = @import("std");
const sim = @import("../../sim/match.zig");
const Effect = @import("../../powers/powers.zig").Effect;
const model = @import("../../catalog/model.zig");
const Vec = @import("../../core/track.zig").Vec;
const Match = sim.Match;
const Tower = sim.Tower;

pub const Lock = struct {
    mode: model.Target,
    point: ?Vec,
};

fn gunner(m: *const Match, t: *const Tower) bool {
    return std.mem.eql(u8, m.data().shop[t.shop].name, "DartlingGunner");
}

fn canUnlock(t: *const Tower) bool {
    return t.mode == .Locked or t.mode == .TargetIndependant;
}

pub fn available(m: *const Match) bool {
    for (m.towers.items) |*t| {
        if ((canUnlock(t) or t.saved_lock != null) and gunner(m, t)) return true;
    }
    return false;
}

// EmergencyUnlockSimBehavior.OnActivate (124d200) toggles between Normal
// and saved priorities. A manual change to Locked takes precedence.
pub fn toggle(m: *Match, effect: *const Effect) !void {
    const restoring = for (m.towers.items) |*t| {
        if (t.saved_lock != null and !canUnlock(t)) break true;
    } else false;
    for (m.towers.items) |*t| {
        if (!gunner(m, t)) continue;
        if (restoring) {
            const saved = t.saved_lock orelse continue;
            t.saved_lock = null;
            if (canUnlock(t)) continue;
            t.mode = saved.mode;
            t.pointer.point = saved.point;
        } else {
            if (!canUnlock(t)) continue;
            t.saved_lock = .{ .mode = t.mode.?, .point = t.pointer.point };
            t.mode = .Normal;
            try @import("../grants.zig").put(m, t.id, effect, effect.emergency.duration);
        }
        t.guidance +%= 1;
    }
}

// ComortaratedStrikeSimBehavior.OnActivate (1249350) retargets every
// TargetSelectedPoint in the owner's mortars, even during cooldown.
pub fn barrage(m: *Match, point: Vec) void {
    for (m.towers.items) |*t| {
        if (!std.mem.eql(u8, m.data().shop[t.shop].name, "MortarMonkey")) continue;
        t.pointer.point = point;
        t.guidance +%= 1;
    }
}
