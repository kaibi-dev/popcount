const Vec = @import("../../core/track.zig").Vec;

pub const Blades = struct {
    const model = @import("../../catalog/model.zig");
    const Spec = @import("../../catalog/types/abilities.zig").Blades.Spec;
    const none = model.none;

    pub const Active = struct {
        spec: Spec,
        at: u32,
        target: u32 = 0,
        pos: Vec = .{},
        ends: u32 = none,
        completed: u32 = 0,
        done: bool = false,
    };

    pub const Entry = struct {
        id: i64,
        slot: u32,
        active: Active,
    };
};

pub const Carpet = struct {
    const Spec = @import("../../catalog/types/aircraft.zig").Carpet.Spec;

    pub const Run = struct {
        owner: i64,
        slot: u32,
        spec: Spec,
        start: Vec,
        direction: Vec,
        angle: f32,
        spacing: f32,
        due: u32,
        interval: u32,
        exit: u32,
        dropped: u32 = 0,
    };
};

pub const FinalStrike = struct {
    const Spec = @import("../../catalog/types/abilities.zig").FinalStrike.Spec;

    pub const Countdown = struct {
        owner: i64,
        slot: u32,
        due: u32,
        fired: u8 = 0,
        spec: Spec,
    };
};

pub const Heat = struct {
    const Buff = @import("../../catalog/types/abilities.zig").Heat.Buff;
    const World = @import("../world.zig").World;

    pub const Counter = struct {
        count: u32 = 0,
        last: u32 = 0,
    };

    pub const State = struct {
        spec: Buff,
        until: u32,
    };

    pub const Pulse = struct {
        state: State,
        owner: i64,
        pos: Vec,
        radius: f32,

        pub fn send(w: *World, slot: u32, radius: f32, spec: Buff) !void {
            const origin = w.data.weapons[slot];
            try w.heat.append(w.alloc, .{
                .owner = origin.owner,
                .pos = origin.pos,
                .radius = radius,
                .state = .{ .spec = spec, .until = w.clock +| spec.duration },
            });
            w.rebind = true;
        }
    };
};

pub const Idol = struct {
    const Wind = @import("../../catalog/types/items.zig").Wind;

    pub const Zone = struct {
        owner: i64,
        pos: Vec,
        cfg: *const Wind,
        index: u32,
    };
};

pub const Mines = struct {
    const Chain = @import("../../catalog/types/weapons.zig").Mines.Chain;
    const World = @import("../world.zig").World;

    pub const Blast = struct {
        owner: i64,
        until: u32,
        rules: Chain,

        pub fn active(self: Blast, w: *const World, slot: u32) bool {
            return w.clock < self.until and self.owner == w.data.weapons[slot].owner;
        }
    };
};

pub const Spikeageddon = struct {
    const Spec = @import("../../catalog/types/abilities.zig").Spikeageddon.Spec;
    const supply = @import("../../catalog/types/supply.zig");
    const std = @import("std");

    pub const Lane = struct {
        path: u32,
        distance: f32,
        previous: ?f32 = null,
        done: bool = false,
        cursor: usize = 0,
        landing: ?supply.Spot = null,
        due: u32 = 0,
        waiting: std.ArrayList(supply.Spot) = .empty,
    };

    pub const Volley = struct {
        owner: i64,
        slot: u32,
        spec: Spec,
        lanes: std.ArrayList(Lane) = .empty,

        pub fn copy(v: Volley, a: std.mem.Allocator, slot: u32) !Volley {
            var next = v;
            next.slot = slot;
            next.lanes = try v.lanes.clone(a);
            for (next.lanes.items) |*lane| lane.waiting = try lane.waiting.clone(a);
            return next;
        }
    };
};

const WardSpec = @import("../../catalog/types/abilities.zig").Ward.Spec;

pub const Ward = struct {
    pub const base = 0x500000000;
    pub const name = "NaturesWardTotem";

    key: i64,
    owner: i64,
    pos: Vec,
    end: u32,
    spec: WardSpec,
    next_bloon: u32,
};
