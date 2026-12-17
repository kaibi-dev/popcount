//! LeapingSword follows a live target until landing. SwordCharge emits
//! one reverse-traveling projectile per exit and waits for all lanes
//! before starting another pass. Both temporarily hide the base attack.
const std = @import("std");
const World = @import("../../sim/world.zig").World;
const model = @import("../../catalog/model.zig");
const Vec = @import("../../core/track.zig").Vec;
const Tower = @import("../../sim/match.zig").Tower;
const Match = @import("../../sim/match.zig").Match;
const Bloon = @import("../../bloons/bloon.zig").Bloon;
const Emission = @import("../../combat/projectile.zig").Emission;
const none = model.none;

pub const Affliction = struct {
    stun: [2]f32,
    status: [2]f32,
    layer: [2]f32,

    // GetDamageAdditive (ffe880) counts each bonus category at most once.
    pub fn bonus(q: Affliction, w: *const World, b: *const Bloon) f32 {
        const l = w.data.layers[b.layer];
        const i: usize = @intFromBool(l.moab);
        var stun = false;
        var affected = b.frozen or b.trance != null or b.wind_step > 0 or b.shove_until > w.clock;
        for (b.effects) |e| {
            const effect = w.data.effects[e.spec];
            if (effect.stun or std.mem.find(u8, effect.name, "Stun") != null) stun = true else if (std.mem.find(u8, effect.name, "SaudaBleed") == null) affected = true;
        }
        var add: f32 = 0;
        if (stun) add += q.stun[i];
        if (affected) add += q.status[i];
        if (l.camo or l.fortified or l.grow_frames != 0) add += q.layer[i];
        return add;
    }
};

pub const Spec = struct {
    weapon: u32,
    area: u32 = none,
    delay: u32,
    finish: u32,
    passes: u32 = 0,

    pub fn validate(s: Spec, d: *const @import("../../catalog/catalog.zig").Definition) !void {
        if (s.weapon >= d.setup.attacks.len or s.area != none and s.area >= d.setup.attacks.len or s.delay > 3600 or s.finish > 3600 or s.passes > 32) return error.InvalidSword;
        if (s.passes == 0) {
            if (s.area == none or s.delay > s.finish) return error.InvalidLanding;
        } else if (!d.setup.attacks[s.weapon].rail_bound or d.setup.attacks[s.weapon].step <= 0) return error.InvalidSwordCharge;
    }

    pub fn target(m: *const Match, t: *const Tower) ?*const Bloon {
        const w = if (m.world) |*world| world else return null;
        var best: f32 = std.math.inf(f32);
        var found: ?*const Bloon = null;
        for (w.bloons.items) |*b| {
            if (b.hp == 0 or b.invulnerable or @abs(b.pos.x) > 150 or @abs(b.pos.y) > 116) continue;
            const left = w.data.paths[b.path].remaining(b.distance);
            const rank = switch (t.mode orelse .First) {
                .Last => -left,
                .Close => b.pos.sub(t.pos).len2(),
                .Strong => -@as(f32, @floatFromInt(b.hp)),
                else => left,
            };
            if (rank < best) {
                best = rank;
                found = b;
            }
        }
        return found;
    }

    pub fn start(s: Spec, m: *const Match, t: *const Tower) !Active {
        var result = Active{ .spec = s, .at = m.tick +| s.delay };
        if (s.passes == 0) {
            const b = target(m, t) orelse return error.MissingTarget;
            result.pos = b.pos;
            result.target = b.id;
            result.ends = m.tick +| s.finish;
        }
        return result;
    }
};

pub const Active = struct {
    spec: Spec,
    at: u32,
    target: u32 = 0,
    pos: Vec = .{},
    ends: u32 = none,
    completed: u32 = 0,
    done: bool = false,

    fn step(s: *Active, w: *World, slot: u32) !void {
        if (s.done) return;
        const q = s.spec;
        if (q.passes == 0) {
            if (s.completed == 0) {
                if (w.indexOf(s.target)) |i| s.pos = w.bloons.items[i].pos;
                if (w.tick >= s.at) {
                    for ([_]u32{ q.weapon, q.area }) |id| {
                        const hit = Emission{ .weapon = slot, .attack = id, .pos = s.pos, .height = w.data.terrain.elevation(s.pos) };
                        try hit.release(w);
                    }
                    try w.flush();
                    s.completed = 1;
                }
            }
        } else if (s.ends == none and w.tick >= s.at) {
            if (s.completed > 0) for (w.shots.items) |shot| {
                if (shot.weapon == slot and shot.attack == q.weapon) return;
            };
            if (s.completed < q.passes) {
                for (w.data.paths, 0..) |path, i| {
                    if (!path.active) continue;
                    const pos = path.point(w.caches[i], path.leak);
                    const shot = Emission{ .weapon = slot, .attack = q.weapon, .pos = pos, .height = w.caches[i].height(path.leak) };
                    const start = w.created.items.len;
                    try shot.release(w);
                    for (w.created.items[start..]) |*p| p.motion.rail = .{ .path = @intCast(i), .distance = path.leak, .offset = .{}, .dz = 0, .reverse = true };
                }
                try w.flush();
                s.completed += 1;
            } else s.ends = w.tick +| q.finish;
        }
        if (w.tick >= s.ends) {
            s.done = true;
            w.rebind = true;
        }
    }
};

pub const Entry = struct {
    id: i64,
    slot: u32,
    active: Active,
    pub fn advance(e: *Entry, w: *World) !void {
        try e.active.step(w, e.slot);
    }
};

pub fn bind(w: *World, m: *const Match) !void {
    var entries: std.ArrayList(Entry) = .empty;
    for (m.abilities.slots.items) |*slot| {
        const movement = slot.blade orelse continue;
        const primary = @import("casting.zig").primary(w.data.weapons[0..w.data.firing], slot.owner) orelse return error.MissingAbilityWeapon;
        try entries.append(w.alloc, .{ .id = slot.id, .slot = primary, .active = movement });
    }
    w.blades = entries.items;
}
