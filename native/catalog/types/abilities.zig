pub const Barrage = struct {
    pub const Shells = struct {
        duration: u32,
        damage: u32,
        count: u32,
        immune: u32,
        modifiers: []const @import("../model.zig").Modifier,
    };

    pub const Spec = struct {
        duration: u32,
        targets: u32,
        attack: u32,
        interval: u32,
        initial: u32,
        jitter: u32,
        missiles: u32,

        pub fn validate(q: Spec, count: usize) !void {
            if (q.attack >= count or q.interval == 0 or q.targets == 0 or q.targets > 10 or q.missiles == 0 or q.duration == 0) return error.InvalidBarrage;
        }
    };

    pub const Active = struct {
        attack: u32,
        interval: u32,
        slot: u32,
        next: u32,
        end: u32,
        remaining: u32,
    };
};

pub const Blades = struct {
    const model = @import("../model.zig");
    const none = model.none;

    pub const Affliction = struct {
        stun: [2]f32,
        status: [2]f32,
        layer: [2]f32,
    };

    pub const Spec = struct {
        weapon: u32,
        area: u32 = none,
        delay: u32,
        finish: u32,
        passes: u32 = 0,

        pub fn validate(s: Spec, d: *const @import("../catalog.zig").Definition) !void {
            if (s.weapon >= d.setup.attacks.len or s.area != none and s.area >= d.setup.attacks.len or s.delay > 3600 or s.finish > 3600 or s.passes > 32) return error.InvalidSword;
            if (s.passes == 0) {
                if (s.area == none or s.delay > s.finish) return error.InvalidLanding;
            } else if (!d.setup.attacks[s.weapon].value(.rail_bound) or d.setup.attacks[s.weapon].step <= 0) return error.InvalidSwordCharge;
        }
    };
};

pub const FinalStrike = struct {
    pub const Spec = struct { delay: u32, interval: u32, attack: u32 };
};

pub const Heat = struct {
    const model = @import("../model.zig");

    pub const Bonus = struct { interval: u32, cooldown: u32, attack: u32 };

    pub const Buff = struct {
        duration: u32,
        damage: f32,
        pierce: f32,
        tags: []const model.Modifier,
    };
};

pub const Spikeageddon = struct {
    pub const Spec = struct {
        count: u32,
        speed: f32,
        reach: f32,
        launch: u32,
        land: u32,
        attack: u32,

        pub fn valid(q: Spec, attacks: usize) bool {
            return q.count > 0 and q.count <= 256 and q.speed > 0 and q.reach > 0 and q.attack < attacks;
        }
    };
};

pub const Ward = struct {
    pub const Spec = struct {
        duration: u32,
        limit: u32,
        retry: u32,
        radius: f32,
        normal: f32,
        moab: f32,
    };
};

pub const Primordial = struct {
    pub const Spec = struct {
        minimum: f32,
        maximum: f32,
        fraction: f32,
        range: f32,
        spread: f32,

        pub fn valid(q: Spec) bool {
            return q.minimum > 0 and q.maximum >= q.minimum and q.fraction > 0 and q.fraction <= 1 and q.range > 0 and q.spread >= 0;
        }
    };
};

pub const Warcry = struct {
    pub const Spec = struct {
        attack: u32,
        interval: u32,
        duration: u32,
        distance: f32,
        range: f32,
    };
};
