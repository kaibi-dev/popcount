//! BonusProjectileAfterInterval (f90c60) counts volleys. The bonus
//! projectile and Firestorm apply the same Heat It Up mutators on expiry.
const model = @import("../../catalog/model.zig");
const World = @import("../../sim/world.zig").World;
const Match = @import("../../sim/match.zig").Match;
const Vec = @import("../../core/track.zig").Vec;

pub const Bonus = struct { interval: u32, cooldown: u32, attack: u32 };
pub const Counter = struct {
    count: u32 = 0,
    last: u32 = 0,

    pub fn volley(c: *Counter, w: *World, slot: u32, q: Bonus) !void {
        c.count +|= 1;
        if (c.count < q.interval or w.clock -| c.last < q.cooldown) return;
        c.count = 0;
        c.last = w.clock;
        const weapon = w.data.weapons[slot];
        const emission = @import("../../combat/projectile.zig").Emission{ .weapon = slot, .attack = q.attack, .pos = weapon.pos, .height = weapon.height };
        try emission.release(w);
        try w.flush();
    }
};

pub const Buff = struct {
    duration: u32,
    damage: f32,
    pierce: f32,
    tags: []const model.Modifier,
};

pub const State = struct {
    spec: Buff,
    until: u32,

    pub fn apply(s: State, effects: *@import("../variants.zig").Effects) !void {
        // HeatItUpDamageMutator (1536c70) clears Lead and Frozen.
        try effects.add(.heat, 0);
        try effects.add(.pierce, s.spec.pierce);
        if (s.spec.damage > 0) try effects.add(.damage, s.spec.damage);
        for (s.spec.tags) |*tag| try effects.append(.{ .kind = .damageModifier, .value = 0, .modifier = tag });
    }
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

    // HeatItUpDamageBuff.Expired (fe6680) excludes the emitter.
    pub fn deliver(p: *const Pulse, m: *Match) void {
        for (m.towers.items) |*t| {
            if (t.id == p.owner or t.pos.sub(p.pos).len2() > p.radius * p.radius) continue;
            t.heat = p.state;
        }
        m.dirty = true;
    }
};
