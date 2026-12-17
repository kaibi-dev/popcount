//! Door Gunner and Deploy use HeliMovement's regular flight controller.
//! The selected tower keeps its identity, attack clocks and owned shots.
//! Only the approach and delivery override the helicopter destination.
const std = @import("std");
const sim = @import("../../sim/match.zig");
const model = @import("../../catalog/model.zig");
const casting = @import("../abilities/casting.zig");
const World = @import("../../sim/world.zig").World;
const Match = sim.Match;
const Tower = sim.Tower;
const Vec = @import("../../core/track.zig").Vec;
const Location = @import("../../maps/placement.zig").Location;
const altitude = 250;

// DoorGunner.IsBanned (115f310) extends Redeploy's static exclusions.
// Player-owned, selectable towers are the only entries in the solo roster.
pub fn accepts(m: *const Match, t: *const Tower, carrier: i64) bool {
    return t.tier() <= 4 and m.profile(t).hero == null and !std.mem.eql(u8, m.data().shop[t.shop].name, "Sheriff") and
        @import("redeploy.zig").allowed(m, t, carrier);
}

pub fn pickup(carrier: *Tower, target: *const Tower) void {
    carrier.trip = .{
        .stage = .pickup,
        .target = target.id,
        .origin = target.pos,
        .destination = target.pos,
        .site = target.terrain,
    };
}

// DoorGunner.Process (1160220) checks for a now-banned target before
// pickup. Refresh here after a purchase or upgrade so a tier-five upgrade
// during approach cancels the trip without waiting for the helicopter.
pub fn refresh(m: *Match, carrier: *Tower) void {
    const trip = carrier.trip orelse return;
    if (trip.stage != .pickup) return;
    const target = m.tower(trip.target);
    if (target == null or !accepts(m, target.?, carrier.id)) carrier.trip = null;
}

pub fn cargo(m: *const Match, carrier: *const Tower) ?*Tower {
    const trip = carrier.trip orelse return null;
    if (trip.stage != .carried and trip.stage != .deploy) return null;
    return m.tower(trip.target);
}

pub fn site(m: *const Match, carrier: *const Tower, pos: Vec) ?Location {
    const target = cargo(m, carrier) orelse return null;
    return m.location(target.shop, pos, target.id);
}

// Deploy.Activate (115b770) and Redeploy.Activate (1184110) both set
// the pickup timer to the Redeploy cooldown, even when the two differ.
pub fn linkCooldown(m: *Match, carrier: i64, deploying: bool) void {
    var redeploy: ?*casting.Slot = null;
    var door: ?*casting.Slot = null;
    for (m.abilities.slots.items) |*s| {
        if (s.owner != carrier) continue;
        if (s.effect(.redeploy) != null) redeploy = s;
        if (s.effect(.doorGunner) != null) door = s;
    }
    const other = redeploy orelse return;
    const duration: f32 = @floatFromInt(other.timer.cooldown);
    if (deploying) other.timer.remaining = duration;
    if (door) |s| s.timer.remaining = duration;
}

pub fn deploy(m: *Match, carrier: *Tower, point: Vec) !void {
    const location = site(m, carrier, point) orelse return error.InvalidPlacement;
    const trip = &carrier.trip.?;
    trip.stage = .deploy;
    trip.destination = point;
    trip.site = location;
    linkCooldown(m, carrier.id, true);
}

// DoorGunner.Process (1160220) and Deploy.Process (115c9c0) use the
// same strict four-unit arrival check as Redeploy. DeployTower (115bf90)
// tests CanPlace again before it releases the suspended footprint.
pub fn arrive(m: *Match, carrier: *Tower, target: *Tower, pos: Vec) void {
    const trip = &carrier.trip.?;
    switch (trip.stage) {
        .pickup => {
            if (!accepts(m, target, carrier.id)) {
                carrier.trip = null;
                return;
            }
            trip.stage = .carried;
            // DisableTower (115dd20) severs a Tech Bot link. Abilities
            // pause while carried and the old link stays removed on drop.
            if (m.powers.links != 0) @import("../../powers/techbot.zig").remove(m, target.id);
            target.lifted = true;
            target.passenger = true;
            target.terrain = .{ .height = altitude };
            target.pos = pos;
        },
        .deploy => {
            const place = site(m, carrier, trip.destination) orelse {
                trip.stage = .carried;
                return;
            };
            target.lifted = false;
            target.passenger = false;
            target.terrain = place;
            target.pos = trip.destination;
            carrier.trip = null;
        },
        else => unreachable,
    }
}

// Recreated for every binding, including private forks. These are the
// round's mutable weapon slots, never pointers into the catalog.
pub const Binding = struct {
    air: u32,
    passenger: ?i64,
    weapons: []const *model.Weapon,
};

pub fn bind(m: *Match, w: *World, weapons: []model.Weapon) !void {
    var bindings: std.ArrayList(Binding) = .empty;
    for (m.towers.items) |*t| {
        const trip = t.trip orelse continue;
        if (!trip.gunner()) continue;
        const primary = casting.primary(weapons, t.id) orelse return error.MissingCarrier;
        const air = weapons[primary].air;
        if (air == model.none or w.data.aircraft[air].heli == null) return error.MissingCarrier;
        var mounted: std.ArrayList(*model.Weapon) = .empty;
        const passenger = cargo(m, t);
        if (passenger) |target| {
            for (weapons) |*slot| {
                if (slot.owner == target.id and slot.air == model.none and slot.activation == null)
                    try mounted.append(w.alloc, slot);
            }
        }
        try bindings.append(w.alloc, .{ .air = air, .passenger = if (passenger) |target| target.id else null, .weapons = mounted.items });
    }
    w.gunners = bindings.items;
}

pub fn controls(w: *const World, air: u32) bool {
    for (w.gunners) |b| if (b.air == air) return true;
    return false;
}

pub fn follow(w: *World, air: u32) void {
    for (w.gunners) |b| {
        if (b.air != air) continue;
        for (b.weapons) |weapon| {
            weapon.pos = w.aircraft[air].pos;
            weapon.height = altitude;
        }
        return;
    }
}

pub fn harvest(m: *Match, w: *const World) void {
    for (w.gunners) |b| {
        const target = m.tower(b.passenger orelse continue) orelse continue;
        target.pos = w.aircraft[b.air].pos;
    }
}
