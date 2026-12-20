//! Encounter-owned mutable state. Object identifiers and immutable catalog
//! indices survive removals and world rebuilds. The arrays are duplicated
//! when a match is forked so scheduled actions never cross branches.
const boss_state = @import("../sim/state/boss.zig");
const World = @import("../sim/world.zig").World;
pub const Actor = boss_state.Actor;
pub const Portal = boss_state.Portal;
pub const Grave = boss_state.Grave;
pub const Heat = boss_state.Heat;
pub const Segment = boss_state.Segment;
pub const Batch = boss_state.Batch;
pub const Target = boss_state.Target;
pub const Zone = boss_state.Zone;
pub const Ball = boss_state.Ball;
pub const Session = boss_state.Session;

pub fn restore(s: *Session, m: *@import("../sim/match.zig").Match, w: *World, previous: ?*const World) !void {
    const a = w.alloc;
    s.info = m.data().info;
    if (previous) |old| {
        s.event = old.boss.event;
        s.actors = try old.boss.actors.clone(a);
        s.batches = try old.boss.batches.clone(a);
        s.flights = try old.boss.flights.clone(a);
        s.curves = try old.boss.curves.clone(a);
        s.zones = try old.boss.zones.clone(a);
        s.balls = try old.boss.balls.clone(a);
        s.destroyed = try old.boss.destroyed.clone(a);
        s.wind = try old.boss.wind.clone(a);
        if (old.boss.cloned_speed.count() != 0) for (w.bloons.items) |b| {
            const clone = old.boss.cloned_speed.get(b.id) orelse continue;
            if (clone.layer == b.layer) try s.cloned_speed.put(a, b.id, clone);
        };
        s.failed = old.boss.failed;
    }
    s.roster = try a.alloc(Target, m.towers.items.len);
    for (m.towers.items, s.roster) |*t, *target| {
        target.* = .{
            .owner = t.id,
            .name = m.data().shop[t.shop].name,
            .pos = t.pos,
            .worth = t.worth,
            .paragon = t.paragon != null,
            .innate_camo = m.profile(t).camo,
        };
        if (previous) |old| if (old.boss.lookup(t.id)) |p| {
            target.stunned_until = p.stunned_until;
            target.locked_until = p.locked_until;
        };
    }
}
