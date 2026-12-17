pub const Adora = struct {
    pub const Light = struct {
        duration: u32,
        scale: f32,
        radius: f32,
        immune: u32,
        damage: u32,
    };

    pub const Sacrifice = struct {
        duration: u32,
        xp: f32,
        rate: f32,
        reach: f32,
        bonus: f32,
        step: f32,
        cap: u32,

        pub fn extra(q: Sacrifice, count: u32) f32 {
            return q.bonus * @as(f32, @floatFromInt(count));
        }
    };

    pub const Ascension = struct {
        pierce: f32,
        damage: f32,
        orb_pierce: f32,
        orb_damage: f32,
        delay: u32,
    };
};

pub const Benjamin = struct {
    pub const Biohack = struct {
        towers: u64,
        duration: u32,
        count: u32,
        damage: f32,
        shutoff: u32,
    };

    pub const Syphon = struct { multiplier: f32, ignore: u64, duration: u32 };

    pub const Regen = struct { amount: f32, extra: f32 };
};

pub const Corvus = struct {
    const magic = @import("spells.zig");
    const Kind = magic.Kind;

    pub const Haunt = struct { mana: u32, bonus: u32, attack: u32 };

    pub const Follower = struct { spirit: u1, spell: ?Kind = null };
};

pub const Psi = struct {
    const model = @import("../model.zig");

    pub const Scream = struct { chance: f32, low: f32, high: f32, speed: f32 };

    pub const Spec = struct {
        tick: f32,
        damage: u32,
        penalty: u32,
        maximum: u32,
        super: u64,
        kill: u32,
        resonance: u32,
        scream: ?Scream = null,

        pub fn validate(q: Spec, n: usize) !void {
            if (q.tick <= 0 or q.damage <= q.penalty or q.maximum == 0 or q.kill >= n or
                (q.resonance != model.none and q.resonance >= n)) return error.InvalidPsi;
            if (q.scream) |s| if (s.chance < 0 or s.chance > 1 or s.low < 0 or s.low > s.high or s.speed <= 0) return error.InvalidPsi;
        }

        // GetFramesUntilBloonCompletelyPopped (1543ed0) uses a single
        // precision damage rate, then truncates the double precision quotient.
        pub fn duration(q: Spec, layer: model.Layer, hp: u32) u32 {
            const points = if (layer.tags & q.super == 0) q.damage else q.damage - q.penalty;
            const rate = (1 / q.tick) * @as(f32, @floatFromInt(points));
            const health: f64 = @floatFromInt(layer.below +| hp);
            return @intFromFloat(@min(health / rate * 60.0, @as(f64, @floatFromInt(q.maximum))));
        }
    };

    pub const Hold = struct {
        end: u32,
        slot: u32,
        attack: u32,
    };
};

pub const Spirit = struct {
    pub const Motion = struct {
        distance: f32,
        tolerance: f32,
        accelerationPerFrame: f32,
        speed: f32,
        minSpeedPerFrame: f32,
        maxSpeedPerFrame: f32,
        rotation: f32,
        accelerateInAngle: f32,
        startDeceleratingIfAngleGreaterThan: f32,
        searchDelay: u32,
        delayUntilNoTargetRetreat: u32,
        delayBetweenIdleMin: u32,
        delayBetweenIdleMax: u32,

        pub fn valid(q: Motion) bool {
            return q.distance >= 1 and q.distance <= 1e5 and q.tolerance > 0 and q.accelerationPerFrame > 0 and
                q.minSpeedPerFrame > 0 and q.maxSpeedPerFrame >= q.minSpeedPerFrame and
                q.delayBetweenIdleMax > q.delayBetweenIdleMin and q.rotation > 0;
        }
    };
};

pub const Trance = struct {
    const Bloon = @import("bloon.zig").Bloon;
    const Vec = @import("../../core/track.zig").Vec;

    pub const up: Vec = .{ .y = 1 };

    pub const Rule = struct {
        speed: f32,
        moab: f32,
        duration: u32,
        cooldown: u32,
        radius: f32,
        cap: u32,
        immune: u32,
    };

    pub const Orbit = struct {
        owner: i64,
        rule: Rule,
        origin: Vec,
        rotation: f32,
        entered: bool = false,
        age: u32 = 0,
        ended: ?u32 = null,

        pub fn approach(self: Orbit, b: *Bloon, to: Vec, rotate: bool) bool {
            const v = to.sub(b.pos);
            const sq = v.len2();
            const step = self.rule.speed;
            if (sq <= step * step) return false;
            const mag = @sqrt(sq);
            const dir = Vec{ .x = v.x / mag, .y = v.y / mag };
            b.pos = b.pos.add(dir.scaled(step));
            if (rotate) b.orient(up.angleTo(dir));
            return true;
        }
    };
};

pub const Vigilante = struct {
    pub const Spec = struct {
        duration: u32,
        cooldown: u32,
        scale: f32,
        rate: f32,
        range: f32,
        value: f32,
        highest: ?u32,
    };
};
