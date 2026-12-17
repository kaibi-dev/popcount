pub const Frost = struct {
    pub const Rime = struct {
        slow: u32,
        freeze: u32,
        burst: u32,
    };

    pub const Tracking = struct {
        minimum: f32,
        acceleration: f32,
        delay: u32,
    };

    pub const Winter = struct {
        ice: u32,
        duration: f32 = 0,
        discount: f32 = 0,
        extra: bool = false,
        xp: ?struct { towers: u64, tier: u32, rate: f32, cap: f32 } = null,
        fragments: []const Fragments = &.{},
    };

    pub const Fragments = struct {
        attack: u32,
        levels: u32,
        minimum: f32,
        acceleration: f32,
        rings: [3]struct { limit: u32, tier: u32, speed: f32, radius: f32 },

        pub fn valid(q: Fragments, count: usize) bool {
            if (q.attack >= count or q.levels > 3 or q.minimum <= 0 or q.acceleration < 0) return false;
            for (q.rings) |ring| if (ring.limit == 0 or ring.limit > 16 or ring.radius <= 0) return false;
            return true;
        }
    };

    pub const Cascade = struct {
        attack: u32,
        targets: u64,
        limit: u32,
        speed: f32,
    };

    pub const Burial = struct {
        attack: u32,
        spacing: u32,
        delay: u32,
        period: u32,
    };
};

pub const Grapple = struct {
    pub const Spec = struct {
        attack: u32,
        hooks: u32,
        zomg: u32,
        large: u64,
        huge: u64,
        bad: u32 = 9999999,
        excluded: u64,
        detect: bool,
        speed: f32,
        tow: f32,
        radius: f32,
        bonus: f32,

        pub fn validate(s: *const Spec, count: usize) !void {
            if (s.attack >= count or s.hooks == 0 or s.hooks > 64 or s.zomg == 0 or s.bad == 0 or s.speed <= 0 or s.tow <= 0) return error.InvalidGrapple;
        }
        pub fn cost(s: *const Spec, tags: u64) u32 {
            return if (tags & s.large != 0) s.zomg else if (tags & s.huge != 0) s.bad else 1;
        }
    };

    pub const Pool = struct {
        capacity: u32,
        spec: Spec,
        gap: u32,
        reload: u32,
    };

    pub const State = struct {
        returning: bool = false,
        wave: u32 = 0,
        tow: f32,
        bonus: f32,
    };
};

pub const Magus = struct {
    pub const Config = struct { capacity: u32, threshold: f32, rate: f32 };

    pub const Gate = enum { any, Consuming, Generating, DrainingOverTime, phoenix };

    pub const Zombie = struct { cost: u32, shot: u32 };

    pub const Rebirth = struct { duration: u32, cost: u32, limit: u32, zombie: u32, explosion: u32 };

    pub const Split = struct { count: u32, spacing: f32 };
};

pub const Mines = struct {
    const place = @import("placement.zig");

    pub const Placement = struct {
        delay: u32,
        radius: f32,
        attack: u32,
        surfaces: []const place.Surface,
    };

    pub const Chain = struct {
        duration: u32,
        multiplier: f32,
        speed: f32,
    };
};

pub const Sniper = struct {
    pub const Config = struct {
        attack: u32,
        damage: u32,
        step: u32,
        minimum: u32,
        maximum: u32,
        progress: f32,
    };
};

pub const Trap = struct {
    pub const Collection = struct {
        delay: u32,
        duration: u32,
        collect: f32,
        salvage: f32,
    };

    pub const Scatter = struct { count: u32, angle: f32, speed: f32, distance: f32 };

    pub const Full = struct { name: []const u8, pierce: f32 };

    pub const Rules = struct {
        full: ?Full = null,
        scatter: ?Scatter = null,
        capacity: f32,
        bonus: f32,
        cooldown: u32,
        shared: bool,
        pickup: Collection,
    };
};
