//! Derive boss effects at the same refresh boundary as other tower
//! support. Store the values on the tower so a fork can rebuild its
//! weapons before the cloned world has been installed.
const match = @import("../sim/match.zig");
const variants = @import("../towers/variants.zig");
const World = @import("../sim/world.zig").World;
const Match = match.Match;
const Tower = match.Tower;

pub const Modifiers = struct {
    rate: f32 = 1,
    range: f32 = 0,
    cooldown: f32 = 0,
    resale: f32 = 0,
    suppress_camo: bool = false,

    pub fn effects(q: Modifiers, out: *variants.Effects) !void {
        if (q.suppress_camo) {
            var keep: usize = 0;
            for (out.slice()) |e| {
                if (e.kind == .visibility) continue;
                out.items[keep] = e;
                keep += 1;
            }
            out.count = keep;
        }
        if (q.rate != 1) try out.add(.rate, q.rate);
        if (q.range != 0) try out.add(.range, q.range);
    }
};

pub fn refresh(m: *Match) void {
    const w = if (m.world) |*world| world else return;
    var global: Modifiers = .{};
    for (w.boss.actors.items) |*s| {
        if (!s.spec(w).family().main() or s.bloon(w) == null) continue;
        switch (s.spec(w).behavior) {
            .Lych => |q| global.resale += q.worth,
            .Phayze => |q| {
                global.suppress_camo = global.suppress_camo or s.portal.suppressed;
                if (s.skulls > 0) global.rate *= q.speeds[s.skulls - 1];
            },
            .Blastapopoulos => |q| {
                global.cooldown += q.cooldown;
                global.range += q.range;
            },
            else => {},
        }
    }
    for (m.towers.items) |*t| {
        t.boss = global;
        if (m.data().shop[t.shop].category == 64) t.boss = .{ .resale = global.resale };
        for (w.boss.zones.items) |zone| {
            if (t.pos.sub(zone.pos).len2() > zone.radius * zone.radius) continue;
            t.boss.range += zone.range;
            t.boss.rate *= zone.rate;
            break;
        }
        t.range += m.profile(t).range * t.boss.range;
        t.cooldown += t.boss.cooldown;
        if (t.boss.suppress_camo) t.camo = m.profile(t).camo or m.profile(t).support.detect_camo;
    }
}

pub fn harvest(m: *Match, w: *World) void {
    w.boss.changed = false;
    for (w.boss.actors.items) |*s| if (s.grave.drain_pending) @import("lych.zig").drain(m, w, s);
    m.refresh();
}

pub fn stunned(m: *const Match, t: *const Tower) bool {
    const w = if (m.world) |*world| world else return false;
    return w.boss.stunned(t.id, m.clock);
}

pub fn canSell(m: *const Match, t: *const Tower) bool {
    if (!t.sellable or t.lifted or m.data().no_sell) return false;
    const w = if (m.world) |*world| world else return true;
    return !w.boss.locked(t.id, m.clock);
}
