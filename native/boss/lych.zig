//! LychBossSuperScript keeps independent drain, regrow and grave clocks.
//! Soul health controls the ethereal phase. Graves continue to spawn
//! undead on their own clocks even while their boss is invulnerable.
const std = @import("std");
const model = @import("../catalog/model.zig");
const spec = @import("spec.zig");
const state = @import("state.zig");
const emit = @import("emission.zig");
const World = @import("../sim/world.zig").World;
const Match = @import("../sim/match.zig").Match;
const Bloon = @import("../bloons/bloon.zig").Bloon;
const Actor = state.Actor;
const Lych = spec.Lych;
fn same(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

pub fn begin(w: *World, s: *Actor, q: Lych) void {
    s.grave.drain = w.clock +| q.drain.initial;
    s.grave.regrow = w.clock +| q.regrow.initial;
    s.next = w.clock +| q.grave.initial;
    w.boss.refresh(w);
}

pub fn skull(w: *World, b: *Bloon, s: *Actor, q: Lych) !void {
    s.setInvulnerable(w, b, true);
    s.grave.waiting = true;
    s.grave.seen_soul = false;
    s.release = model.none;
    s.next = w.clock;
    s.speed = q.ghost_speed;
    b.effects = &.{};
    @import("../bloons/status.zig").refresh(b, w);
    try emit.trigger(w, b, .skull, 1);
}

// ProcessEthereal (13560c0) sums MiniLych, not the undead they emit.
// It waits 61 ticks after the last soul disappears, or 301 ticks if
// every soul was destroyed before the very first health sample.
fn ethereal(w: *World, b: *Bloon, s: *Actor, q: Lych) void {
    var amount: u32 = 0;
    for (w.boss.actors.items) |*part| {
        if (part.parent != b.encounter or part.spec(w).behavior != .MiniLych) continue;
        if (part.bloon(w)) |soul| amount +|= soul.hp;
    }
    s.armour = amount;
    if (amount > 0) {
        s.grave.seen_soul = true;
        return;
    }
    if (s.grave.seen_soul) {
        if (s.release == model.none) s.release = w.clock +| 61;
        if (w.clock < s.release) return;
    } else if (w.clock -| s.next < 301) return;
    s.setInvulnerable(w, b, false);
    s.speed = 1;
    s.grave.waiting = false;
    s.grave.drain = w.clock +| q.drain.exit;
    s.grave.regrow = w.clock +| q.regrow.exit;
    s.next = w.clock +| q.grave.exit;
}

// TriggerTombstoneAbility (1357020) increments all previous tombstones
// before creating another. IncreaseTier (1363a70) disables their regular
// spawner when the rush starts and triggers DestroySelfAction with delay.
fn spawnGrave(w: *World, b: *Bloon, q: Lych) !void {
    for (w.boss.actors.items) |*old| {
        if (old.parent != b.encounter or old.spec(w).behavior != .Tombstone or old.release != model.none) continue;
        const child = old.bloon(w) orelse continue;
        const cfg = old.spec(w).behavior.Tombstone;
        old.grave.tier += 1;
        if (old.grave.tier >= cfg.rush) {
            try emit.trigger(w, child, .rush, 1);
            old.release = w.clock +| cfg.destroy;
        }
    }
    try emit.queue(w, .{
        .owner = b.encounter,
        .path = b.path,
        .wave = b.wave,
        .layer = q.tombstone,
        .started = w.clock +| 1,
        .hp = q.grave_hp,
        .ahead = q.grave_offset,
    });
}

pub fn grave(w: *World, b: *Bloon, s: *Actor, q: spec.Grave) !void {
    if (s.release != model.none) {
        if (w.clock >= s.release) {
            // DestroySelfAction.Process (130e8d0) destroys without damage.
            // The factory retains the unlinked row with its original HP
            // and a cleared transform until Factory.Flush (1eaaa50).
            try w.boss.destroyed.append(w.alloc, .{ .id = b.id, .layer = b.layer, .path = b.path, .hp = b.hp, .distance = b.distance });
            b.hp = 0;
        }
    } else if (s.next <= w.clock) {
        s.next = w.clock +| q.interval;
        try emit.trigger(w, b, .regular, 1);
    }
}

// SpawnTombstoneBloonsAction.SpawnBloon (1331f90) changes a clone of
// the model, leaving naturally occurring blimps at ordinary round stats.
pub fn undead(w: *World, b: *Bloon, source: *const Actor) !void {
    if (source.parent == model.none) return;
    const owner = &w.boss.actors.items[source.parent];
    if (owner.spec(w).behavior != .Lych) return;
    const q = owner.spec(w).behavior.Lych;
    const name = w.boss.info[b.layer].name;
    const hp = if (same(name, "UndeadMoab")) q.moab_hp else if (same(name, "UndeadBfb")) q.bfb_hp else if (same(name, "UndeadZomg")) q.zomg_hp else return;
    if (hp != 0) b.hp = hp;
    const speed = w.data.layers[b.layer].speed;
    b.speed = speed * q.grave_speed + speed;
    try w.boss.cloned_speed.put(w.alloc, b.id, .{ .layer = b.layer, .speed = b.speed.? });
}

pub fn advance(w: *World, b: *Bloon, s: *Actor, q: Lych) !void {
    if (s.grave.waiting) return ethereal(w, b, s, q);
    if (b.invulnerable) return;
    if (w.clock >= s.grave.drain) {
        s.grave.drain = w.clock +| q.drain.interval;
        // Process (13565c0) decrements regrowDuration in this same pass.
        s.grave.regrow = @max(s.grave.regrow, w.clock +| q.after_drain -| 1);
        s.grave.drain_pending = true;
        w.boss.refresh(w);
    }
    if (w.clock >= s.grave.regrow) {
        s.grave.regrow = w.clock +| q.regrow.interval;
        // HealSelfAction.PerformAction (13121e0). The number of skulls
        // already reached scales the percentage of original maximum HP.
        const factor = @as(f32, @floatFromInt(s.skulls)) * q.increase + 1;
        const heal: u32 = @intFromFloat(factor * q.heal * @as(f32, @floatFromInt(s.maximum)));
        b.hp = @min(s.maximum, b.hp +| heal);
    }
    if (w.clock >= s.next) {
        s.next = w.clock +| q.grave.interval;
        try spawnGrave(w, b, q);
    }
}

fn listed(names: []const []const u8, entry: []const u8) bool {
    for (names) |name| if (same(name, entry)) return true;
    return false;
}

// AbsorbTowerBuffsAction.PerformAction (13048b0). Apply at harvest so
// the current tick's newly activated grants have joined the match list.
pub fn drain(m: *Match, w: *World, s: *Actor) void {
    s.grave.drain_pending = false;
    const b = s.bloon(w) orelse return;
    const q = s.spec(w).behavior.Lych;
    for (w.data.allies) |*ally| {
        const t = w.boss.lookup(ally.owner) orelse continue;
        if (t.paragon or (q.radius > 0 and t.pos.sub(b.pos).len2() > q.radius * q.radius)) continue;
        if (ally.state.level == 0 and ally.state.acid == 0 and ally.state.block == 0) continue;
        if (listed(q.always, "AcidicMixtureBuff")) {
            ally.state.acid = 0;
            ally.state.acid_source = 0;
        }
        if (listed(q.always, "BerserkerBrew")) {
            ally.state.level = 0;
            ally.state.brew = 0;
            ally.state.brew_source = 0;
            ally.state.block = 0;
            ally.state.duration = 0;
        }
        t.stunned_until = @max(t.stunned_until, w.clock +| q.stun);
    }
    var keep: usize = 0;
    const grants = &m.abilities.grants;
    for (grants.items) |g| {
        const name: []const u8 = switch (g.effect.*) {
            .zone => |z| z.name,
            .ultra => "Ultraboost",
            .overclock => "Overclock",
            .arms => "CallToArms",
            .turbo => "Turbo",
            .morph => "TotalTransformation",
            .club => "SuperMonkeyFanClub",
            .increaseRange => "IncreaseRange",
            else => "",
        };
        if (name.len != 0 and !listed(q.ignored, name) and (g.until > w.clock or listed(q.always, name))) {
            if (w.boss.lookup(g.target)) |t| {
                if (!t.paragon and (q.radius <= 0 or t.pos.sub(b.pos).len2() <= q.radius * q.radius)) {
                    t.stunned_until = @max(t.stunned_until, w.clock +| q.stun);
                    if (g.kind() == .overclock) m.abilities.overclock = null;
                    continue;
                }
            }
        }
        grants.items[keep] = g;
        keep += 1;
    }
    grants.items.len = keep;
}
