//! Adora's short-lived weapon changes are independent of her permanent
//! Sun God transformation. CheckAdoraCanFire (f92f30) looks on the weapon
//! and its immediate parent (1b93fb0). The tower transformation is further
//! up the entity tree, so it does not impose a tower-wide firing delay.
const std = @import("std");
const specs = @import("../../catalog/types/heroes.zig");
const match = @import("../../sim/match.zig");
const Match = match.Match;
const Tower = match.Tower;
const Effect = @import("../../powers/powers.zig").Effect;
const grant = @import("../grants.zig");
const within = @import("../support.zig").within;
pub const Light = specs.Adora.Light;
pub const Sacrifice = specs.Adora.Sacrifice;
pub const Ascension = specs.Adora.Ascension;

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
        if (m.profile(other).ascension == null) continue;
        if (other.ascended != null or !within(t.pos, other.pos, @max(t.range, other.range))) continue;
        // Transform (100c3e0) stamps elapsed. ApplyDark (100b760)
        // changes the display without restarting that clock.
        other.ascended = m.clock;
        m.dirty = true;
    }
}
