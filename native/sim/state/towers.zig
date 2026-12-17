pub const DoorGunner = struct {
    const model = @import("../../catalog/model.zig");

    // Recreated for every binding, including private forks. These are the
    // round's mutable weapon slots, never pointers into the catalog.
    pub const Binding = struct {
        air: u32,
        passenger: ?i64,
        weapons: []const *model.Weapon,
    };
};

pub const Grapple = struct {
    const Pool = @import("../../catalog/types/weapons.zig").Grapple.Pool;

    // MultiHookManager.SetHooksNoLongerAvailable (10778f0) holds used ropes
    // until the last one is spent. All ropes then reload after the last tow.
    pub const Manager = struct {
        pool: *const Pool,
        slot: u32,
        owner: i64,
        camo: bool,
        ready: u32 = 0,
        left: u32 = 0,
    };
};

pub const Resupply = struct {
    const Burst = @import("../../catalog/types/income.zig").Resupply.Burst;

    pub const Pending = struct {
        owner: i64,
        slot: u32,
        due: u32,
        spec: *const Burst,
        left: u32,
    };
};

pub const Scrapper = struct {
    const track = @import("../../core/track.zig");
    const Snapshot = @import("../../catalog/types/scrapper.zig").Snapshot;
    const Held = @import("../../catalog/types/scrapper.zig").Held;
    const Vec = track.Vec;
    const std = @import("std");

    pub const State = struct {
        queue: std.ArrayList(Held) = .empty,
        direction: Vec,
        scrap: f32,
        deposited: f32 = 0,
        paused: bool = false,

        pub fn init(alloc: std.mem.Allocator, initial: Snapshot) !State {
            var s = State{ .direction = initial.direction, .scrap = initial.scrap, .deposited = initial.deposited };
            try s.queue.appendSlice(alloc, initial.queue);
            return s;
        }

        pub fn save(self: *const State) Snapshot {
            return .{ .queue = self.queue.items, .direction = self.direction, .scrap = self.scrap, .deposited = self.deposited };
        }

        pub const Credit = struct { earned: f32, returned: f32 };
    };
};

pub const Sky = struct {
    const Vec = @import("../../core/track.zig").Vec;

    pub const Rod = struct {
        visited: bool = false,
        slot: u32,
        pos: Vec,
        bolt: u32,
        radius: f32,
        interval: u32,
        expiry: u32,
        available: u32 = 0,
    };

    // ActivateLightningRodZap.Process (1140c00) follows placement order,
    // restarting at the owning tower once all of its current rods were visited.
    pub const Chain = struct {
        ready: u32 = 0,
        last: ?Vec = null,
    };
};

pub const Sniper = struct {
    const Config = @import("../../catalog/types/weapons.zig").Sniper.Config;

    pub const Charge = struct {
        owner: i64,
        slot: u32,
        target: u32,
        start: u32,
        spec: *const Config,
    };
};

pub const Timing = struct {
    const Combo = @import("../../catalog/types/timing.zig").Combo;

    pub const Streak = struct {
        id: i64,
        rule: Combo,
        count: u32 = 0,
        expires: u32 = 0,

        pub fn fired(s: *Streak, clock: u32) void {
            if (clock > s.expires) s.count = 0;
            s.count = @min(s.count +| 1, s.rule.maximum);
            s.expires = clock +| s.rule.reset;
        }
    };
};
