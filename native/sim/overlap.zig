//! Continuous spawns in Apopalypse. Simulation.OnRoundEmissionEnd (bf4fc0)
//! starts the next wave immediately. Spawner.CheckForRoundEnd (12b1a70)
//! resolves all cleared rounds independently, even out of emission order.
const std = @import("std");
const Allocator = std.mem.Allocator;
const World = @import("world.zig").World;

const Round = struct {
    n: u32,
    income: f32 = 1,
    held: bool = true,
};

pub const State = struct {
    spawned: u32 = 0,
    last: u32 = 0,
    next: bool = false,
    changed: bool = false,
    pending: std.ArrayList(Round) = .empty,

    pub fn clone(s: *const State, a: Allocator) !State {
        var result = s.*;
        result.pending = try s.pending.clone(a);
        return result;
    }

    pub fn push(s: *State, a: Allocator, n: u32) !void {
        try s.pending.append(a, .{ .n = n });
        s.spawned = n;
        s.next = false;
    }

    fn hold(s: *State, n: u32) void {
        for (s.pending.items) |*r| if (r.n == n) {
            r.held = true;
            return;
        };
    }

    pub fn scan(s: *State, w: *const World) bool {
        const done = w.cursor >= w.data.schedule.len;
        if (!done and s.pending.items.len == 1) return false;
        s.next = done and s.spawned < s.last;
        for (s.pending.items) |*r| r.held = !done and r.n == s.spawned;
        for (w.bloons.items) |*b| s.hold(b.wave);
        if (w.dragging) for (w.cycles[0..w.data.firing]) |*c| {
            if (c.drag) |d| if (d.victim == 0) s.hold(d.wave);
        };
        for (w.shots.items) |*p| if (p.motion.hook) |hook| {
            if (hook.returning) s.hold(hook.wave);
        };
        s.changed = s.next;
        for (s.pending.items) |r| if (!r.held) {
            s.changed = true;
            break;
        };
        return s.changed;
    }

    pub fn pop(s: *State) ?u32 {
        for (s.pending.items, 0..) |r, i| if (!r.held) {
            return s.pending.orderedRemove(i).n;
        };
        return null;
    }

    pub fn current(s: *const State) ?u32 {
        return if (s.pending.items.len == 0) null else s.pending.items[0].n;
    }

    // CheckForRoundEnd (12b1a70) passes the highest contiguous completion
    // to Simulation.RoundEnd (bf7d60), even with later waves still active.
    pub fn completed(s: *const State) u32 {
        return if (s.current()) |n| n - 1 else s.spawned;
    }
};
