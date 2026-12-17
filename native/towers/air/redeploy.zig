//! Redeploy (1188ea0, 1188320, 11879d0, 1184970). Reserve the destination,
//! fly to the original tower, suspend it at pickup and restore it on landing.
const std = @import("std");
const Vec = @import("../../core/track.zig").Vec;
const Location = @import("../../maps/placement.zig").Location;
const Match = @import("../../sim/match.zig").Match;
const Tower = @import("../../sim/match.zig").Tower;
const World = @import("../../sim/world.zig").World;
const none = @import("../../catalog/model.zig").none;

pub const Trip = struct {
    target: i64,
    origin: Vec,
    destination: Vec,
    site: Location,
    stage: enum { approach, transfer, pickup, carried, deploy } = .approach,

    pub fn gunner(trip: Trip) bool {
        return trip.stage == .pickup or trip.stage == .carried or trip.stage == .deploy;
    }

    pub fn goal(trip: Trip) ?Vec {
        return switch (trip.stage) {
            .approach, .pickup => trip.origin,
            .transfer, .deploy => trip.destination,
            .carried => null,
        };
    }
};

pub fn accepts(m: *const Match, t: *const Tower) bool {
    return allowed(m, t, -1);
}

pub fn allowed(m: *const Match, t: *const Tower, except: i64) bool {
    if (t.lifted or t.trip != null or m.abilities.shifting(t.id) or std.mem.endsWith(u8, m.profile(t).name, "-Paragon")) return false;
    for (m.towers.items) |*carrier| if (carrier.trip) |trip| {
        if (trip.target == t.id and carrier.id != except) return false;
    };
    const name = m.data().shop[t.shop].name;
    inline for (.{ "HeliPilot", "MonkeyAce", "BananaFarm", "MonkeyVillage", "MonkeyAcademy", "Pontoon", "PortableLake", "PetRabbitBase", "BeastHandler", "DungeonStatue", "Rosalia", "PortableLakePro" }) |banned|
        if (std.mem.eql(u8, name, banned)) return false;
    if (std.mem.eql(u8, name, "MonkeyBuccaneer") or std.mem.eql(u8, name, "SuperMonkey")) return t.tiers[0] < 4;
    if (std.mem.eql(u8, name, "Bloonscrapper")) return t.tiers[2] < 3;
    return true;
}

pub fn begin(m: *Match, carrier: *Tower, target: *const Tower, pos: Vec, duration: u32) !void {
    const loc = m.location(target.shop, pos, target.id) orelse return error.InvalidPlacement;
    // StartRedeploy (1188ea0) directly repositions a tower when
    // there is no air unit. Process (1188320) counts absolute frames.
    if (m.profile(carrier).aircraft == null) {
        const moved = m.tower(target.id) orelse return error.InvalidTarget;
        moved.pos = pos;
        moved.terrain = loc;
        moved.lifted = duration != 0;
        moved.resume_at = if (duration == 0) 0 else m.tick +| duration;
        m.refresh();
        return;
    }
    carrier.trip = .{ .target = target.id, .origin = target.pos, .destination = pos, .site = loc };
    m.dirty = true;
}

pub fn reserved(m: *const Match, shape: @import("../../maps/placement.zig").Shape, pos: Vec, exclude: i64) bool {
    for (m.towers.items) |*t| {
        const trip = t.trip orelse continue;
        if (trip.target == exclude or trip.stage == .pickup or trip.stage == .carried) continue;
        const target = m.tower(trip.target) orelse continue;
        if (shape.overlaps(pos, m.data().shop[target.shop].shape, trip.destination)) return true;
    }
    return false;
}

pub fn cancel(m: *Match, id: i64) void {
    for (m.towers.items) |*t| {
        const trip = t.trip orelse continue;
        if (t.id == id or trip.target == id) {
            if (m.tower(trip.target)) |target| {
                target.lifted = false;
                target.passenger = false;
            }
            t.trip = null;
        }
    }
}

pub fn move(w: *World, idx: u32) void {
    if (w.data.aircraft[idx].delivery) |p| {
        if (w.aircraft[idx].pos.sub(p).len2() < 16) w.rebind = true;
    }
}

pub fn harvest(m: *Match, w: *World) void {
    var refresh = false;
    for (m.towers.items) |*carrier| {
        const trip = if (carrier.trip) |*q| q else continue;
        const target = m.tower(trip.target) orelse {
            carrier.trip = null;
            m.dirty = true;
            continue;
        };
        const index = @import("../abilities/casting.zig").primary(w.data.weapons[0..w.data.firing], carrier.id) orelse continue;
        const air = w.data.weapons[index].air;
        if (air == none) continue;
        const destination = w.data.aircraft[air].delivery orelse continue;
        if (w.aircraft[air].pos.sub(destination).len2() >= 16) continue;
        refresh = true;
        if (trip.gunner()) {
            @import("door_gunner.zig").arrive(m, carrier, target, w.aircraft[air].pos);
        } else if (trip.stage == .approach) {
            trip.stage = .transfer;
            target.lifted = true;
        } else {
            target.lifted = false;
            target.pos = trip.destination;
            target.terrain = trip.site;
            carrier.trip = null;
        }
    }
    if (refresh) m.refresh();
}

// CustomMovement.onlyMoveDuringRound is false. Fly between rounds without
// ticking attacks, ability cooldowns, round income or the bloon schedule.
pub fn idle(w: *World) void {
    for (w.data.weapons[0..w.data.firing]) |slot| {
        if (!slot.controller or slot.air == none or w.data.aircraft[slot.air].delivery == null) continue;
        @import("air.zig").advance(&w.aircraft[slot.air], w, slot);
        if (w.gunners.len != 0) @import("door_gunner.zig").follow(w, slot.air);
        move(w, slot.air);
    }
}
