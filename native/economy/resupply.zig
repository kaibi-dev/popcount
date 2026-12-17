//! A support aircraft creates a delayed pickup. Ammunition uses a separate
//! absolute timer, so firing or collecting the cash crate cannot grant ammo.
const std = @import("std");
const World = @import("../sim/world.zig").World;
const sim = @import("../sim/match.zig");
const model = @import("../catalog/model.zig");
const Vec = @import("../core/track.zig").Vec;
const Collection = @import("../towers/trap.zig").Collection;

pub const Flight = struct {
    wait: u32,
    lives: bool,
    pickup: Collection,
};

pub const Drop = struct {
    air: bool,
    angle: f32,
    jitter: f32,
    speed: f32,
    radius: [2]f32,
    border: f32,
    release: u32,
    amount: f32,
    lives: bool,
    pickup: Collection,

    pub fn send(d: Drop, w: *World, slot: u32) !void {
        const src = w.data.weapons[slot];
        var pos = src.pos;
        if (d.air) {
            if (src.air == model.none) return error.MissingAircraft;
            const start = w.aircraft[src.air].pos;
            // AngleToMapCenter.ProjectilesCreated (f8ee00) draws an offset
            // even when the configured random range is zero.
            const jitter = @as(f32, @floatFromInt(w.rng.between(0, 1000))) * d.jitter / 1000 - d.jitter * 0.5;
            const dir = Vec.forward(start.scaled(-1).rotation() + d.angle + jitter);
            pos = start.add(dir.scaled(d.speed * (1.0 / 60.0) * @as(f32, @floatFromInt(d.release))));
            pos.x = std.math.clamp(pos.x, -150, 150);
            pos.y = std.math.clamp(pos.y, -116, 116);
        } else {
            pos = @import("economy.zig").Farm.randomPosition(d.radius, d.border, pos, &w.rng) orelse return;
            _ = w.rng.between(0, 1000); // Offset.ProjectilesCreated (fa4aa0)
        }
        w.fire_count += 1;
        w.next_shot += 1;
        if (d.amount <= 0) return;
        if (w.economy.pickups.items.len >= model.max_entities) return error.TooManyPickups;
        try w.economy.pickups.append(w.alloc, .{
            .owner = src.owner,
            .farm = model.none,
            .value = d.amount,
            .drop = .{ .wait = d.release, .lives = d.lives, .pickup = d.pickup },
            .start = pos,
            .end = pos,
            .pos = pos,
            .start_z = 0,
            .end_z = 0,
            .duration = 0,
        });
    }
};

pub const Ammo = struct {
    delay: u32,
    shots: u32,
    duration: u32 = 0,
    maim: u32 = model.none,
    limit: u32,
    tiers: [3]u32,
    radius: f32,
    damage: f32,
    pierce: f32,
    life: f32,
    immune: u32,

    // SniperAmmoSwapBehavior.DoAbility (118c460) counts the source as
    // the first recipient, then visits eligible teammates in factory order.
    pub fn grant(q: *const Ammo, m: *sim.Match, owner: i64) void {
        const src = m.tower(owner) orelse return;
        const round = Magazine{ .source = owner, .spec = q, .remaining = q.shots, .until = if (q.duration > 0) m.clock +| q.duration +| 1 else model.none };
        src.magazine = round;
        var count: u32 = 1;
        others: for (m.towers.items) |*t| {
            if (count >= q.limit) break;
            if (t.shop != src.shop or t.id == owner) continue;
            for (t.tiers, q.tiers) |level, minimum| if (level < minimum) continue :others;
            if (q.radius > 0 and t.pos.sub(src.pos).len2() > q.radius * q.radius) continue;
            t.magazine = round;
            count += 1;
        }
    }
};

pub const Magazine = struct {
    source: i64,
    spec: *const Ammo,
    remaining: u32,
    until: u32,
};

pub const Burst = struct {
    drop: Drop,
    count: u32,
    delay: u32,
    gap: u32,
    between: bool,
};

pub const Pending = struct {
    owner: i64,
    slot: u32,
    due: u32,
    spec: *const Burst,
    left: u32,
};

pub fn bind(w: *World, m: *const sim.Match, old: ?*const World) !void {
    for (m.towers.items) |*t| if (m.profile(t).crates) |*spec| {
        const slot = @import("../towers/abilities/casting.zig").primary(w.data.weapons[0..w.data.firing], t.id) orelse return error.MissingSupply;
        if (old) |source| for (source.supplies.items) |prior| {
            if (prior.owner != t.id) continue;
            var q = prior;
            q.slot = slot;
            try w.supplies.append(w.alloc, q);
        };
        if (!m.ready_for_round) continue;
        // EmissionsPerRoundFilter.Process (f9ad80), count == 1.
        const start = w.data.economy.first +| (w.data.economy.duration / 2);
        if (start < w.data.weapons[slot].not_before) continue;
        try w.supplies.append(w.alloc, .{
            .slot = slot,
            .owner = t.id,
            .spec = spec,
            .due = start +| spec.delay,
            .left = spec.count,
        });
    };
}

pub fn advance(w: *World) !void {
    var keep: usize = 0;
    for (w.supplies.items) |request| {
        var q = request;
        if (w.tick >= q.due and (w.active or q.spec.between)) {
            if (w.clock >= w.data.weapons[q.slot].muted_until) try q.spec.drop.send(w, q.slot);
            q.left -= 1;
            if (q.left == 0) continue;
            q.due +|= q.spec.gap;
        }
        w.supplies.items[keep] = q;
        keep += 1;
    }
    w.supplies.items.len = keep;
}
