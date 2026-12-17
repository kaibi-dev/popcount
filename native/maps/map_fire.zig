//! Map actions use a non-firing weapon slot so that pierce, child shots,
//! slowing, damage and pop income use the same combat path as tower attacks.
const std = @import("std");
const model = @import("../catalog/model.zig");
const Vec = @import("../core/track.zig").Vec;
const Match = @import("../sim/match.zig").Match;
const none = model.none;
pub const owner: i64 = -2;

pub const Spec = struct {
    attack: u32,
    position: [3]f32,
    direction: f32 = 0,
    targeted: bool = false,
    delay: u32 = 0,
    roundDamage: u32 = 0,
};

pub const Counter = struct {
    event: u32,
    pos: Vec,
    radius2: f32,
    threshold: u32,
    cooldown: u32,
    after: u32,
    active: bool,
    count: u32 = 0,
    triggered: bool = false,
};

pub fn popped(world: *@import("../sim/world.zig").World, pos: Vec, count: u32) void {
    // BloonsPoppedTrigger.OnBloonPopped (12ba040). Each threshold is
    // independent, so rearming the lowest stage cannot reset a higher one.
    for (world.map_counters) |*q| {
        if (!q.active or q.triggered or world.tick < q.after) continue;
        const delta = pos.sub(q.pos);
        if (delta.x * delta.x + delta.y * delta.y > q.radius2) continue;
        q.count +|= count;
        if (q.count < q.threshold) continue;
        q.count = 0;
        q.triggered = true;
        q.after = world.tick +| q.cooldown;
        world.rebind = true;
    }
}

pub fn deliver(m: *Match) void {
    for (m.maps.fire.counters) |*q| {
        if (!q.triggered) continue;
        q.triggered = false;
        @import("map_events.zig").notify(m, .{ .kind = .pops, .id = q.event });
    }
}

const Pending = struct { due: u32 = none, replacement: ?u32 = null };

pub const State = struct {
    counters: []Counter = &.{},
    pending: []Pending = &.{},
    next: u32 = none,

    const Allocator = std.mem.Allocator;
    pub fn init(a: Allocator, spec: *const @import("maps.zig").Spec) !State {
        const pending = try a.alloc(Pending, spec.shots.len);
        @memset(pending, .{});
        var counters: std.ArrayList(Counter) = .empty;
        for (spec.events, 0..) |e, i| for (e.triggers) |t| if (t.kind == .pops) {
            try counters.append(a, .{
                .event = @intCast(i),
                .pos = .{ .x = t.center[0], .y = t.center[1] },
                .radius2 = t.threshold * t.threshold,
                .threshold = t.round,
                .cooldown = t.period,
                .after = t.period,
                .active = e.active,
            });
        };
        return .{ .pending = pending, .counters = counters.items };
    }
    pub fn clone(s: *const State, a: Allocator) !State {
        return .{ .next = s.next, .pending = try a.dupe(Pending, s.pending), .counters = try a.dupe(Counter, s.counters) };
    }

    // EmitProjectileAction.PerformAction / Process (12bbe60 / 12bbf70).
    // An immediate action is queued before combat on the next tick.
    pub fn queue(s: *State, m: *Match, index: u32) void {
        const q = m.data().maps.shots[index];
        const due = m.tick +| @max(1, q.delay);
        s.pending[index].due = due;
        s.next = @min(s.next, due);
    }

    pub fn dispatch(s: *State, m: *Match) !void {
        s.next = none;
        for (s.pending, 0..) |*p, i| {
            if (p.due <= m.tick + 1) {
                const spec = m.data().maps.shots;
                var q = spec[i];
                if (p.replacement) |id| q.attack = spec[id].attack;
                try emit(m, q);
                p.due = none;
            }
            s.next = @min(s.next, p.due);
        }
    }
};

fn emit(m: *Match, q: Spec) !void {
    const w = &m.world.?;
    const slot: u32 = for (w.data.weapons, 0..) |item, i| {
        if (item.owner == owner) break @intCast(i);
    } else return error.MissingMapWeapon;
    var weapon = w.data.weapons[slot];
    weapon.pos = .{ .x = q.position[0], .y = q.position[1] };
    weapon.height = q.position[2];
    weapon.attack = q.attack;
    if (q.roundDamage > 0) {
        const extra = q.roundDamage *| (m.spawning() -| 1);
        weapon.attack = try m.bank.derive(m.storage.allocator(), w.data.attacks, q.attack, .{}, &.{.{ .kind = .damage, .value = @floatFromInt(extra) }});
        w.variants = m.bank.values.items;
    }
    const attack = w.attack(weapon.attack);
    const aim = if (q.targeted) @import("../bloons/bloon.zig").select(w, weapon, attack, null, null) else null;
    try w.addShot(.{
        .id = w.next_shot,
        .weapon = slot,
        .attack = weapon.attack,
        .pos = weapon.pos,
        .origin = weapon.pos,
        .height = weapon.height,
        .dir = Vec.forward(q.direction),
        .ttl = attack.duration(&w.rng),
        .pierce = attack.pierce,
        .step = attack.step,
        .radius = attack.radius,
        .target = if (aim) |target| target.id else 0,
    });
    w.next_shot += 1;
}
