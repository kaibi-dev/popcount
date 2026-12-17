pub const Commerce = struct {
    const model = @import("../model.zig");

    pub const Cashback = struct {
        group: u8,
        targets: u64,
        value: f32,
        limit: u32,
        cap: f32,
    };

    pub const Empire = struct {
        limit: u32,
        merchant: f32,
        favoured: f32,
        damage: f32,
        modifiers: [2]model.Modifier,
    };

    pub const Config = struct {
        sell: f32 = 0,
        cashback: ?Cashback = null,
        additional: ?Cashback = null,
        merchant: bool = false,
        empire: ?Empire = null,
        market: ?struct { multiplier: f32, limit: u32 } = null,
        flagship: f32 = 1,
        naval_paragon: f32 = 1,
        naval: enum { none, always, water } = .none,
    };
};

pub const Resupply = struct {
    const Collection = @import("weapons.zig").Trap.Collection;
    const model = @import("../model.zig");

    pub const Flight = struct {
        wait: u32,
        lives: bool,
        pickup: Collection,
    };

    pub const Drop = struct {
        air: bool,
        angle: f32,
        jitter: f32,
        speed: f32,
        radius: [2]f32,
        border: f32,
        release: u32,
        amount: f32,
        lives: bool,
        pickup: Collection,
    };

    pub const Ammo = struct {
        delay: u32,
        shots: u32,
        duration: u32 = 0,
        maim: u32 = model.none,
        limit: u32,
        tiers: [3]u32,
        radius: f32,
        damage: f32,
        pierce: f32,
        life: f32,
        immune: u32,
    };

    pub const Burst = struct {
        drop: Drop,
        count: u32,
        delay: u32,
        gap: u32,
        between: bool,
    };
};
