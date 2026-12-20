//! Drones fly independently, while their parent's range and priority
//! control the set of candidates that their pursuit supplier can return.
const std = @import("std");
const specs = @import("../../catalog/types/aircraft.zig");
const model = @import("../../catalog/model.zig");
const enemy = @import("../../bloons/bloon.zig");
const World = @import("../../sim/world.zig").World;
const Vec = @import("../../core/track.zig").Vec;

// The unarmed UAV deployment attack isn't part of PCAT's child graph.
pub fn launcher(m: *@import("../../sim/match.zig").Match) !u32 {
    const n = m.data().setup.attacks.len;
    for (m.bank.values.items, 0..) |v, i| if (std.mem.eql(u8, v.attack_name, "AttackModel_UAV")) return @intCast(n + i);
    const alloc = m.storage.allocator();
    const index: u32 = @intCast(n + m.bank.values.items.len);
    try m.bank.keys.append(alloc, .{ .base = model.none, .change = .{}, .effects = &.{} });
    errdefer _ = m.bank.keys.pop();
    try m.bank.values.append(alloc, .{ .attack_name = "AttackModel_UAV", .weapon_name = "WeaponModel_Weapon", .projectile_name = "ProjectileModel_Projectile", .step = 0, .lifetime = 1, .damage = 0, .pierce = 1, .radius = 0, .period = 60, .reach = 0, .camo = false, .sees_camo = false, .collidable = false });
    return index;
}

pub fn initialize(w: *World, index: u32) !bool {
    const slot = w.data.weapons[index];
    const cfg = w.data.aircraft[slot.air];
    const cycle = &w.cycles[index];
    const state = &w.aircraft[slot.air];
    if (cfg.drone) |d| {
        state.drone.before = state.pos;
        // Membership is sampled before each heli moves. An aircraft
        // later in the list still exposes its previous sample.
        const r = cfg.heli.?.repel_radius;
        for (w.aircraft, w.data.aircraft, 0..) |neighbor, setup, j| {
            if (slot.air == j or setup.drone == null) continue;
            const entered = &state.drone.entered[neighbor.drone.ordinal];
            if (state.pos.sub(neighbor.drone.before).len2() >= r * r) entered.* = 0 else if (entered.* == 0) {
                entered.* = w.tick;
            }
        }
        state.drone.swarm = slot.slot >= Swarm.base;
        if (cycle.companion.born == null) {
            cycle.companion.born = w.tick;
            // DroneIdle.Process (1049b90) unpauses the heli on the
            // tick the spawn delay expires, before its movement pass.
            state.delay -|= 1;
            state.drone.moving = state.destination != null;
            state.drone.reposition = w.rng.between(d.idle.low, d.idle.high);
            return true;
        }
        if (state.delay != 0) state.drone.ignore -|= 1;
        // DroneIdle.Process (1049b90) reads the previous weapon target
        // before the heli asks for its own pursuit target this tick.
        state.drone.has_target = if (cycle.tracked) |t| w.indexOf(t.id) != null else false;
        // PursuitSettingCustom.GetPursuitTarget (1105660) takes the
        // first ground priority result, including TargetStrong's tie order.
        var source = slot;
        source.air = model.none;
        state.drone.aim = if (d.returning or state.drone.ignore != 0) null else enemy.select(w, source, w.attack(slot.attack), null, null);
        if (state.drone.aim) |*aim| aim.offset = .{};
    } else if (slot.slot == @import("../subtower.zig").Phoenix.slot and cfg.plane != null) {
        if (cycle.companion.born == null) {
            const attack: u32 = for (w.variants, 0..) |v, i| {
                if (std.mem.eql(u8, v.attack_name, "AttackModel_UAV")) break @intCast(w.data.attacks.len + i);
            } else return false;
            cycle.companion.born = w.tick + 1;
            try w.fires.append(w.alloc, .{ .owner = slot.owner, .attack = attack, .rate = 60, .offset = 0, .last = w.tick });
            try w.addShot(.{ .id = w.next_shot, .attack = attack, .weapon = index, .pos = slot.pos, .origin = slot.pos, .dir = .{}, .height = 0, .ttl = 1, .pierce = 1, .radius = 0, .step = 0 });
            w.next_shot += 1;
            state.following = false;
            state.angle = 0;
            return true;
        }
        if (cycle.companion.born.? == w.tick) return true;
    }
    return false;
}

pub const Fleet = specs.Drones.Fleet;

pub const Swarm = struct {
    pub const base = 0x300000;
    fleet: *const Fleet,
    expires: u32,
    returning: bool = false,
    removed: u16 = 0,

    pub fn gone(self: Swarm, i: usize) bool {
        return self.removed & (@as(u16, 1) << @intCast(i)) != 0;
    }

    // DroneSwarm.Process (1161350) removes each returning aircraft
    // individually when its center crosses the parent's landing radius.
    pub fn recall(self: *Swarm, m: *@import("../../sim/match.zig").Match, owner: i64) bool {
        const t = m.tower(owner) orelse return true;
        const world = if (m.world) |*w| w else return true;
        if (!self.returning) m.dirty = true;
        self.returning = true;
        var active = false;
        for (world.data.weapons[0..world.data.firing]) |w| {
            if (w.owner != owner or w.air == model.none or w.slot < base) continue;
            const i = (w.slot - base) / 64;
            if (i >= self.fleet.count or self.gone(i)) continue;
            if (world.aircraft[w.air].pos.sub(t.pos).len2() < self.fleet.end_radius) {
                self.removed |= @as(u16, 1) << @intCast(i);
                m.dirty = true;
            } else active = true;
        }
        return !active;
    }
};
pub const Setup = specs.Drones.Setup;
pub const Pilot = specs.Drones.Pilot;

// HeliGroupOffset.CalculateAvailableOffsets (136bc40) puts one aircraft
// in the center, then fills rings with at least 15 units of spacing.
pub fn formation(index: usize, count: usize) Vec {
    if (index == 0) return .{};
    var start: usize = 1;
    var radius: f32 = 15;
    while (start < count) : (radius += 15) {
        const angle = 2 * std.math.asin(7.5 / radius) * @import("../../core/track.zig").degrees;
        const capacity: usize = @intFromFloat(360.01 / angle);
        if (index < start + capacity) {
            const remaining = count - start;
            const step = if (remaining > capacity) angle else 360.0 / @as(f32, @floatFromInt(remaining));
            return Vec.forward(@as(f32, @floatFromInt(index - start)) * step).scaled(radius);
        }
        start += capacity;
    }
    unreachable;
}

test "drone swarm shares the permanent fleet's pursuit rings" {
    try std.testing.expectEqual(Vec{}, formation(0, 4));
    try std.testing.expectEqual(Vec.forward(120).scaled(15), formation(2, 4));
    try std.testing.expectEqual(Vec.forward(180.00002).scaled(15), formation(4, 8));
    try std.testing.expectEqual(Vec{ .y = 30 }, formation(7, 8));
}

pub fn guide(p: *Pilot, world: *World, cfg: Setup, w: model.Weapon, pos: Vec, lead: f32, old: ?Vec) Vec {
    if (cfg.returning) return w.pos;
    if (p.ignore != 0) {
        p.ignore -= 1;
        return old orelse pos;
    }
    if (p.moving or p.has_target) {
        p.idle_frames = 0;
        p.quiet = 0;
        p.outside = 0;
    }
    if (p.has_target) p.moving = false;
    if (!p.moving and p.aim != null) {
        const aim = p.aim.?;
        const b = &world.bloons.items[world.indexOf(aim.id).?];
        p.idle_frames +|= 1;
        if (!p.has_target) p.quiet +|= 1;
        const path = world.data.paths[b.path];
        const lookahead = @min(b.distance + (lead + world.data.layers[b.layer].radius * 0.5), path.length);
        const cache = world.caches[b.path];
        const goal = if (world.cached) cache.sample(lookahead) else path.point(cache, lookahead);
        // PursuitSettingCustom.FinalTweakToPursuitDestination (11052d0).
        if (goal.sub(w.pos).len2() < cfg.range * cfg.range) {
            p.last_inside = goal;
        } else if (p.last_inside == null) {
            p.last_inside = if (b.pos.sub(w.pos).len2() < cfg.range * cfg.range) b.pos else w.pos;
        }
        var i: usize = 0;
        var count: usize = 0;
        for (world.data.aircraft, 0..) |a, j| if (a.drone != null) {
            if (j == w.air) i = count;
            count += 1;
        };
        // HeliGroupOffset.TowerDestroyed (136c2f0) invalidates the
        // cached offsets on HeliPilot sales only. A returning swarm
        // leaves the permanent drones in their assigned ring slots.
        p.formation_size = @max(p.formation_size, count);
        return p.last_inside.?.add(formation(i, p.formation_size));
    }
    if (p.moving) {
        p.quiet = 0;
        const stop = world.data.aircraft[w.air].heli.?.stop;
        if (pos.sub(old.?).len2() >= stop * stop) return old.?;
        p.moving = false;
    }
    p.quiet +|= 1;
    p.outside = if (pos.sub(w.pos).len2() > cfg.range * cfg.range) p.outside +| 1 else 0;
    if (p.quiet < cfg.idle.return_after or (p.outside < cfg.idle.return_after and p.idle_frames < p.reposition)) {
        p.idle_frames +|= 1;
        return old orelse pos;
    }
    // DroneIdle.IdleMove (1049230) draws radius before direction.
    var point = old orelse pos;
    var blocked = false;
    for (0..3) |_| {
        const r = cfg.radius + @as(f32, @floatCast(world.rng.double() * (cfg.range - cfg.radius)));
        const v = Vec.forward(@floatCast(world.rng.double() * 360)).scaled(r);
        const next = w.pos.add(.{ .x = @trunc(v.x * 100) / 100, .y = @trunc(v.y * 100) / 100 });
        if (blocked or @abs(next.x) > 150 or @abs(next.y) > 116) continue;
        for (world.aircraft, world.data.aircraft, 0..) |s, setup, i| {
            const drone = setup.drone orelse continue;
            if (drone.owner != cfg.owner) continue;
            // IdleMove scans DroneSupport on the tower entity. The
            // ability's additional swarm lives on the ability entity.
            if (s.drone.swarm) continue;
            const other = if (i == w.air) point else if (s.drone.moving) s.destination orelse s.pos else s.pos;
            if (other.sub(next).len2() < cfg.clearance * cfg.clearance) {
                // IdleMove keeps the failed clearance flag across trials
                // but still consumes all subsequent random samples.
                blocked = true;
                break;
            }
        } else {
            // SetCustomMovement is called for every valid sample.
            point = next;
            p.moving = true;
        }
    }
    p.outside = 0;
    p.idle_frames = 0;
    p.reposition = world.rng.between(cfg.idle.low, cfg.idle.high);
    return point;
}
