//! A support aircraft creates a delayed pickup. Ammunition uses a separate
//! absolute timer, so firing or collecting the cash crate cannot grant ammo.
const std = @import("std");
const specs = @import("../catalog/types/income.zig");
const World = @import("../sim/world.zig").World;
const sim = @import("../sim/match.zig");
const model = @import("../catalog/model.zig");
const Vec = @import("../core/track.zig").Vec;
pub const Flight = specs.Resupply.Flight;
pub const Drop = specs.Resupply.Drop;

pub fn send(d: Drop, w: *World, slot: u32) !void {
    const src = w.data.weapons[slot];
    var pos = src.pos;
    var dir: Vec = .{};
    var height: f32 = 0;
    if (d.air) {
        if (src.air == model.none) return error.MissingAircraft;
        const start = w.aircraft[src.air].pos;
        height = w.aircraft[src.air].height;
        // AngleToMapCenter.ProjectilesCreated (f8ee00) draws an offset
        // even when the configured random range is zero.
        const jitter = @as(f32, @floatFromInt(w.rng.between(0, 1000))) * d.jitter / 1000 - d.jitter * 0.5;
        dir = Vec.forward(start.scaled(-1).rotation() + d.angle + jitter);
        // Age.Process (fac0c0) expires before the final travel step.
        const step = dir.scaled(d.speed * (1.0 / 60.0));
        pos = start.add(step.scaled(@floatFromInt(d.release -| 1)));
        pos.x = std.math.clamp(pos.x, -150, 150);
        pos.y = std.math.clamp(pos.y, -116, 116);
    } else {
        pos = @import("economy.zig").Farm.randomPosition(d.radius, d.border, pos, &w.rng) orelse return;
        // RandomPositionBasic.GetTargets (111e710).
        height = w.data.terrain.elevation(pos) + 2;
        _ = w.rng.between(0, 1000); // Offset.ProjectilesCreated (fa4aa0)
    }
    w.fire_count += 1;
    const id = w.next_shot;
    const attack = if (d.amount > 0) transport(w, d) else null;
    var link: @FieldType(@import("economy.zig").Pickup, "projectile") = null;
    if (attack) |index| {
        const a = w.attack(index);
        link = .{ .id = id, .model = .{ .name = a.projectile_name, .pierce = a.pierce } };
        const start = if (d.air) w.aircraft[src.air].pos else pos;
        try w.addShot(.{
            .id = id,
            .weapon = slot,
            .attack = index,
            .pos = start,
            .origin = start,
            .height = height,
            .dir = dir,
            .step = a.step,
            .ttl = a.lifetime,
            .pierce = a.pierce,
            .radius = a.radius,
        });
    }
    w.next_shot += 1;
    if (d.amount <= 0) return;
    if (w.economy.pickups.items.len >= model.max_entities) return error.TooManyPickups;
    try w.economy.pickups.append(w.alloc, .{
        .owner = src.owner,
        .projectile = link,
        .farm = model.none,
        .value = d.amount,
        .drop = .{ .wait = d.release, .lives = d.lives, .pickup = d.pickup },
        .start = pos,
        .end = pos,
        .pos = pos,
        .start_z = height,
        .end_z = height,
        .duration = 0,
    });
}

// PCAT 117 stores the drop schedule independently of the ordinary
// attack table. Older catalogs may have only the schedule.
fn transport(w: *const World, d: Drop) ?u32 {
    const name = if (d.air) (if (d.lives) "AttackModel_AttackLives_" else "AttackModel_AttackCash_") else "AttackModel_Attack_";
    for (w.data.attacks, 0..) |*a, i| {
        if (a.triggers.len != 1 or !std.mem.eql(u8, a.attack_name, name)) continue;
        if (!std.mem.eql(u8, a.projectile_name, if (d.air) "ProjectileModel_Projectile" else "ProjectileModel_Plane")) continue;
        const parcel = w.attack(a.triggers[0].child);
        if (parcel.lifetime != d.pickup.duration or a.step != d.speed * (1.0 / 60.0)) continue;
        if (std.mem.eql(u8, parcel.projectile_name, "ProjectileModel_Collectable")) return @intCast(i);
    }
    return null;
}

pub const Ammo = specs.Resupply.Ammo;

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

pub const Magazine = struct {
    source: i64,
    spec: *const Ammo,
    remaining: u32,
    until: u32,
};

pub const Burst = specs.Resupply.Burst;
pub const Pending = @import("../sim/state/towers.zig").Resupply.Pending;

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
            if (w.clock >= w.data.weapons[q.slot].muted_until) try send(q.spec.drop, w, q.slot);
            q.left -= 1;
            if (q.left == 0) continue;
            q.due +|= q.spec.gap;
        }
        w.supplies.items[keep] = q;
        keep += 1;
    }
    w.supplies.items.len = keep;
}
