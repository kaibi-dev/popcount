//! Adora's short-lived weapon changes are independent of her permanent
//! Sun God transformation. The latter delays only the parent weapon.
const std = @import("std");
const match = @import("../../sim/match.zig");
const Match = match.Match;
const Tower = match.Tower;
const Effect = @import("../../powers/powers.zig").Effect;
const grant = @import("../grants.zig");
const within = @import("../support.zig").within;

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

fn solar(m: *const Match, t: *const Tower) bool {
    return t.tiers[0] >= 3 and std.mem.eql(u8, m.data().shop[t.shop].name, "SuperMonkey");
}

pub fn accepts(m: *const Match, t: *const Tower) bool {
    const p = m.profile(t);
    if (p.hero != null or t.lifted or std.mem.endsWith(u8, p.name, "-Paragon")) return false;
    if (std.mem.eql(u8, m.data().shop[t.shop].name, "DungeonStatue")) return false;
    if (p.support.ice > 0) for (m.towers.items) |*other| {
        if (other.terrain.dependent and within(t.pos, other.pos, p.support.ice)) return false;
    };
    return true;
}

// BloodSacrifice.Activate (114aea0) grants XP using worth, destroys the
// target, then computes bounded stacks from that same pre-removal value.
pub fn sacrifice(m: *Match, origin: *Tower, target: *const Tower, effect: *const Effect) !void {
    const q = effect.sacrifice;
    const id = origin.id;
    const removed = target.id;
    const worth = target.worth;
    const count: u32 = @intFromFloat(@min(@as(f32, @floatFromInt(q.cap)), worth / q.step));
    _ = try @import("hero.zig").give(m, origin, worth * q.xp);
    m.remove(removed, false);
    const owner = m.tower(id) orelse return error.MissingAbilityOwner;
    try grant.put(m, id, effect, q.duration);
    grant.find(m, id, .sacrifice).?.count = count;
    m.refresh();
    for (m.towers.items) |*t| {
        if (!solar(m, t) or !within(t.pos, owner.pos, owner.range)) continue;
        try grant.put(m, t.id, effect, q.duration);
        grant.find(m, t.id, .sacrifice).?.count = count;
    }
    m.refresh();
}

// OnTowerUpgraded / CheckTransformation (100c0d0, 100bb30) checks both
// towers' radii. Promoting a hero after a Sun God was placed is a new event.
pub fn upgraded(m: *Match, t: *const Tower) void {
    if (t.tiers[0] != 5 or !solar(m, t)) return;
    for (m.towers.items) |*other| {
        const q = m.profile(other).ascension orelse continue;
        if (other.ascended != null or !within(t.pos, other.pos, @max(t.range, other.range))) continue;
        other.ascended = m.tick +| q.delay;
        m.dirty = true;
    }
}
